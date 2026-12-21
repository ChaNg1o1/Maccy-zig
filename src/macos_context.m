#import "macos_intent.h"
#import "macos_jev.h"
#import "macos_clipboard.h"
#import <ApplicationServices/ApplicationServices.h>
#import <os/lock.h>

static NSString *const kEnabled = @"MZLocalTaskMemory";
static NSString *const kLearn = @"MZLocalLearning";
static NSString *const kBridge = @"MZContextAdapters";
static NSString *const kCopyLabels = @"MZLocalCopyLabels";
static NSString *const kRerank = @"MZContextRerank";

int mz_task_enabled(void) { return [NSUserDefaults.standardUserDefaults boolForKey:kEnabled]; }
BOOL mz_task_copy_labels(void) { return mz_task_enabled() && [NSUserDefaults.standardUserDefaults boolForKey:kCopyLabels]; }
BOOL mz_task_learns(void) { return mz_task_enabled() && [NSUserDefaults.standardUserDefaults boolForKey:kLearn]; }
BOOL mz_task_bridge_enabled(void) { return mz_task_enabled() && [NSUserDefaults.standardUserDefaults boolForKey:kBridge]; }
BOOL mz_task_shares_ranking(void) {
  return mz_task_enabled() && mz_jev_enabled() &&
      [[NSUserDefaults.standardUserDefaults dictionaryForKey:kRerank][mz_jev_image_endpoint()] boolValue];
}

NSArray<NSNumber *> *mz_task_settings(void) {
  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  return @[@(mz_task_enabled()), @([defaults boolForKey:kLearn]), @([defaults boolForKey:kBridge]),
           @([[defaults dictionaryForKey:kRerank][mz_jev_image_endpoint()] boolValue]), @([defaults boolForKey:kCopyLabels])];
}

void mz_task_configure(BOOL enabled, BOOL learn, BOOL bridge, BOOL share, BOOL labels) {
  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  [defaults setBool:enabled forKey:kEnabled];
  [defaults setBool:learn forKey:kLearn];
  [defaults setBool:bridge forKey:kBridge];
  [defaults setBool:labels forKey:kCopyLabels];
  NSMutableDictionary *services = [[defaults dictionaryForKey:kRerank] mutableCopy] ?: [NSMutableDictionary dictionary];
  services[mz_jev_image_endpoint()] = @(share);
  [defaults setObject:services forKey:kRerank];
}

static NSString *mz_safe_string(id text, NSUInteger limit) {
  if (![text isKindOfClass:NSString.class] || ![text length] || mz_jev_looks_like_secret(text)) return nil;
  NSString *value = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (!value.length) return nil;
  if (value.length <= limit) return value;
  return [value substringWithRange:[value rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, limit)]];
}

static id mz_attr(id object, CFStringRef attribute) {
  if (!object || CFGetTypeID((__bridge CFTypeRef)object) != AXUIElementGetTypeID()) return nil;
  CFTypeRef value = NULL;
  AXError status = AXUIElementCopyAttributeValue((__bridge AXUIElementRef)object, attribute, &value);
  return status == kAXErrorSuccess ? CFBridgingRelease(value) : nil;
}

static id mz_first_attr(id object, CFStringRef attribute) {
  id value = mz_attr(object, attribute);
  return [value isKindOfClass:NSArray.class] ? [value firstObject] : nil;
}

static NSString *mz_label_text(id object) {
  NSString *title = mz_safe_string(mz_attr(object, kAXTitleAttribute), 80);
  if (title) return title;
  if ([mz_attr(object, kAXRoleAttribute) isEqual:(__bridge id)kAXStaticTextRole]) {
    return mz_safe_string(mz_attr(object, kAXValueAttribute), 80);
  }
  return mz_safe_string(mz_attr(object, kAXDescriptionAttribute), 80);
}

static BOOL mz_selection_range(id field, CFRange *range) {
  id value = mz_attr(field, kAXSelectedTextRangeAttribute);
  return value && CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID() &&
      AXValueGetValue((__bridge AXValueRef)value, kAXValueTypeCFRange, range) &&
      range->location >= 0 && range->length >= 0;
}

static NSString *mz_text_range(id field, CFRange range) {
  if (range.length <= 0 || range.length > 256) return nil;
  AXValueRef position = AXValueCreate(kAXValueTypeCFRange, &range);
  if (!position) return nil;
  CFTypeRef value = NULL;
  AXError status = AXUIElementCopyParameterizedAttributeValue((__bridge AXUIElementRef)field,
      kAXStringForRangeParameterizedAttribute, position, &value);
  CFRelease(position);
  id result = status == kAXErrorSuccess ? CFBridgingRelease(value) : nil;
  return [result isKindOfClass:NSString.class] ? result : nil;
}

static BOOL mz_secure_field(id field) {
  return [mz_attr(field, kAXSubroleAttribute) isEqual:(__bridge id)kAXSecureTextFieldSubrole];
}

// The app may support headings and selected cells without exposing any text
// input. Bound the traversal and never inspect the contents of adjacent fields.
static void mz_add_structure(NSMutableDictionary *frame, id field) {
  id selected = mz_first_attr(field, kAXSelectedCellsAttribute) ?: mz_first_attr(field, kAXSelectedRowsAttribute)
      ?: mz_first_attr(field, kAXSelectedChildrenAttribute);
  id cell = selected ?: field;
  NSString *column = mz_label_text(mz_first_attr(cell, kAXColumnHeaderUIElementsAttribute));
  NSString *row = mz_label_text(mz_first_attr(cell, kAXRowHeaderUIElementsAttribute));
  if (column) frame[@"column"] = column;
  if (row) frame[@"row"] = row;
  id index = mz_attr(cell, kAXRowIndexRangeAttribute);
  CFRange range;
  if (index && CFGetTypeID((__bridge CFTypeRef)index) == AXValueGetTypeID() &&
      AXValueGetValue((__bridge AXValueRef)index, kAXValueTypeCFRange, &range) && range.location >= 0) {
    frame[@"record"] = [NSString stringWithFormat:@"row-%ld", (long)range.location];
  }
  NSString *item = mz_label_text(selected);
  if (item) frame[@"selected_item"] = item;
  NSString *identifier = mz_safe_string(mz_attr(field, kAXIdentifierAttribute), 64);
  if (identifier) frame[@"identifier"] = identifier;
  NSMutableArray *groups = [NSMutableArray array];
  for (int depth = 0; depth < 5; depth++) {
    cell = mz_attr(cell, kAXParentAttribute);
    if (!cell || [mz_attr(cell, kAXRoleAttribute) isEqual:(__bridge id)kAXWindowRole]) break;
    NSString *name = mz_safe_string(mz_attr(cell, kAXTitleAttribute), 64);
    if (name && ![groups containsObject:name]) [groups addObject:name];
  }
  if (groups.count) frame[@"group"] = [groups componentsJoinedByString:@" / "];
}

// Lark and Finder often put the selected conversation or file outside the
// focused control. Inspect only selection metadata, with a hard walk budget.
static NSString *mz_window_selection(id root, NSTimeInterval deadline, int depth, int *budget) {
  if (!root || depth > 10 || (*budget)-- <= 0 || NSProcessInfo.processInfo.systemUptime >= deadline) return nil;
  id role = mz_attr(root, kAXRoleAttribute);
  if ([role isEqual:(__bridge id)kAXListRole] || [role isEqual:(__bridge id)kAXTableRole] ||
      [role isEqual:(__bridge id)kAXOutlineRole]) {
    id selected = mz_first_attr(root, kAXSelectedRowsAttribute) ?: mz_first_attr(root, kAXSelectedChildrenAttribute);
    NSString *name = mz_label_text(selected);
    if (!name && selected) name = mz_label_text(mz_first_attr(selected, kAXChildrenAttribute));
    if (name) return name;
  }
  if ([role isEqual:(__bridge id)kAXStaticTextRole] || [role isEqual:(__bridge id)kAXTextFieldRole] ||
      [role isEqual:(__bridge id)kAXTextAreaRole]) return nil;
  CFArrayRef values = NULL;
  if (AXUIElementCopyAttributeValues((__bridge AXUIElementRef)root, kAXChildrenAttribute, 0, 6, &values) != kAXErrorSuccess || !values) return nil;
  NSArray *children = CFBridgingRelease(values);
  for (id child in children) {
    NSString *match = mz_window_selection(child, deadline, depth + 1, budget);
    if (match) return match;
    if (*budget <= 0) break;
  }
  return nil;
}

NSDictionary *mz_task_ax_frame(pid_t pid, BOOL panel, NSString *copied) {
  if (pid <= 0) return nil;
  NSDictionary *ax = mz_jev_ax_context(pid, panel);
  if (!ax) return nil;
  NSMutableDictionary *frame = [NSMutableDictionary dictionary];
  for (NSString *key in @[@"app_bundle_id", @"app_name", @"window_title", @"window_document",
      @"focused_field_kind", @"focused_field_label", @"focused_field_placeholder", @"focused_field_help",
      @"focused_field_identifier", @"text_before_caret", @"text_after_caret",
      @"text_at_the_end_of_the_view", @"text_the_paste_would_replace"]) {
    NSString *value = mz_safe_string(ax[key], 160);
    if (value) frame[key] = value;
  }
  NSArray *prior = ax[@"text_before_the_field"];
  if (prior.count) {
    NSString *nearby = mz_safe_string([prior componentsJoinedByString:@" "], 320);
    if (nearby) frame[@"nearby"] = nearby;
  }
  if (!AXIsProcessTrusted()) return frame;
  id app = CFBridgingRelease(AXUIElementCreateApplication(pid));
  if (!app) return frame;
  AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)app, 0.075);
  id field = panel ? mz_jev_captured_focus(pid) : nil;
  if (!field) field = mz_attr(app, kAXFocusedUIElementAttribute);
  if (mz_secure_field(field)) return nil;
  NSString *bundle = frame[@"app_bundle_id"] ?: @"";
  BOOL chat = [@[@"com.larksuite.larkApp", @"com.electron.lark", @"com.bytedance.feishu", @"com.tinyspeck.slackmacgap"]
               containsObject:bundle];
  if (chat || [bundle isEqual:@"com.apple.finder"]) {
    int budget = 32;
    NSString *selected = mz_window_selection(mz_attr(app, kAXFocusedWindowAttribute),
        NSProcessInfo.processInfo.systemUptime + 0.06, 0, &budget);
    if (selected) frame[chat ? @"conversation" : @"selected_item"] = selected;
  }
  if (!field) return frame;
  if (!panel && !copied) frame[@"focus_handle"] = field;
  if (copied.length && mz_task_copy_labels()) frame[@"copy_allowed"] = @YES;
  mz_add_structure(frame, field);
  CFRange selection;
  if (copied.length && mz_selection_range(field, &selection) && selection.length > 0) {
    NSString *excerpt = mz_text_range(field, CFRangeMake(selection.location, MIN(64, selection.length)));
    if (excerpt.length && [copied hasPrefix:excerpt]) {
      if (mz_task_copy_labels()) {
        AXValueRef argument = AXValueCreate(kAXValueTypeCFRange, &selection);
        CFTypeRef result = NULL;
        if (argument && AXUIElementCopyParameterizedAttributeValue((__bridge AXUIElementRef)field,
              kAXBoundsForRangeParameterizedAttribute, argument, &result) == kAXErrorSuccess && result) {
          CGRect bounds = CGRectNull;
          if (CFGetTypeID(result) == AXValueGetTypeID() && AXValueGetValue(result, kAXValueTypeCGRect, &bounds) &&
              !CGRectIsEmpty(bounds)) frame[@"selection_box"] = [NSValue valueWithRect:bounds];
          CFRelease(result);
        }
        if (argument) CFRelease(argument);
      }
      CFIndex length = MIN(96, selection.location);
      NSString *before = mz_safe_string(mz_text_range(field, CFRangeMake(selection.location - length, length)), 96);
      if (before) frame[@"copy_prefix"] = before;
      if (selection.location < LONG_MAX - selection.length - 48) {
        NSString *after = mz_safe_string(mz_text_range(field, CFRangeMake(selection.location + selection.length, 48)), 48);
        if (after) frame[@"copy_suffix"] = after;
      }
    }
  }
  return frame;
}

// A successful key post is not proof that the target inserted text. Only
// verify an exact short value at the original insertion point, in the same field.
NSDictionary *mz_task_receipt(id field, NSString *expected) {
  if (!field || !expected.length || expected.length >= 64 || mz_jev_looks_like_secret(expected) || mz_secure_field(field)) return nil;
  CFRange range;
  if (!mz_selection_range(field, &range) || range.location > LONG_MAX - 256) return nil;
  NSString *old = mz_text_range(field, CFRangeMake(range.location, expected.length));
  if ([old isEqual:expected]) return nil;
  return @{@"field": field, @"offset": @(range.location), @"value": expected};
}

BOOL mz_task_observed(NSDictionary *receipt) {
  id field = receipt[@"field"];
  NSString *value = receipt[@"value"];
  if (!field || !value.length || mz_secure_field(field)) return NO;
  CFRange range;
  CFIndex start = [receipt[@"offset"] longValue];
  if (!mz_selection_range(field, &range) || range.location != start + (CFIndex)value.length || range.length != 0) return NO;
  return [mz_text_range(field, CFRangeMake(start, value.length)) isEqual:value];
}

// Capture the change count at the switch, before a slow database poll can
// attribute a just-copied item to the destination or to our own panel.
static os_unfair_lock ownerLock = OS_UNFAIR_LOCK_INIT;
static NSInteger lastChange = -1;
static NSDictionary *ownerHint;

void mz_task_change_owner(NSRunningApplication *previous, NSRunningApplication *current) {
  NSInteger count = mz_task_enabled() ? mz_clipboard_change_count() : -1;
  NSDictionary *hint = nil;
  if (previous.bundleIdentifier.length && previous.processIdentifier != current.processIdentifier) {
    hint = @{@"app_bundle_id": previous.bundleIdentifier, @"pid": @(previous.processIdentifier),
             @"change": @(count), @"stamp": @(NSProcessInfo.processInfo.systemUptime)};
  }
  os_unfair_lock_lock(&ownerLock);
  if (count < 0 || !previous) ownerHint = nil;
  else if (count != lastChange && lastChange >= 0) ownerHint = hint;
  lastChange = count;
  os_unfair_lock_unlock(&ownerLock);
}

NSDictionary *mz_task_copy_context(NSRunningApplication *front, NSString *marker, NSInteger change) {
  if (!mz_task_enabled()) return nil;
  os_unfair_lock_lock(&ownerLock);
  NSDictionary *hint = ownerHint;
  os_unfair_lock_unlock(&ownerLock);
  if ([hint[@"change"] integerValue] == change && NSProcessInfo.processInfo.systemUptime - [hint[@"stamp"] doubleValue] < 2 &&
      (!marker || [hint[@"app_bundle_id"] isEqual:marker])) return hint;
  if (marker && ![marker isEqual:front.bundleIdentifier]) return @{@"app_bundle_id": marker};
  if (!front.bundleIdentifier.length || front.processIdentifier == getpid()) return nil;
  return @{@"app_bundle_id": front.bundleIdentifier, @"pid": @(front.processIdentifier),
           @"change": @(change), @"stamp": @(NSProcessInfo.processInfo.systemUptime)};
}

#pragma mark - Local, opt-in application hints

static CFStringRef mz_context_port(void) {
  return CFSTR("io.github.chang1o1.MaccyZig.context.v1");
}

static BOOL mz_adapter_matches(NSString *adapter, NSString *bundle) {
  if (!bundle.length) return NO;
  if ([adapter isEqual:@"browser"]) {
    return [bundle hasPrefix:@"com.google.Chrome"] || [bundle isEqual:@"org.chromium.Chromium"] ||
           [bundle isEqual:@"com.brave.Browser"] || [bundle isEqual:@"com.microsoft.edgemac"];
  }
  if ([adapter isEqual:@"zed"]) return [bundle hasPrefix:@"dev.zed.Zed"];
  if (![adapter isEqual:@"shell"]) return NO;
  return [@[@"com.apple.Terminal", @"com.googlecode.iterm2", @"com.mitchellh.ghostty",
            @"net.kovidgoyal.kitty", @"org.alacritty", @"com.github.wez.wezterm", @"dev.warp.Warp-Stable",
            @"com.microsoft.VSCode", @"dev.zed.Zed", @"com.openai.codex", @"io.appmakes.otty"] containsObject:bundle];
}

// Accept a narrow schema instead of letting bridge input overwrite AX data,
// the destination identity, timestamps, or arbitrary model instructions.
static NSDictionary *mz_sanitize_hint(NSDictionary *message) {
  if (![message isKindOfClass:NSDictionary.class]) return nil;
  NSString *adapter = message[@"adapter"];
  if (![adapter isKindOfClass:NSString.class]) return nil;
  NSArray *keys = @{@"browser": @[@"host", @"route", @"field", @"column", @"record"],
                    @"zed": @[@"project", @"file", @"symbol", @"language", @"diagnostic"],
                    @"shell": @[@"project", @"branch", @"command_kind", @"exit_status", @"directory"]}[adapter];
  if (!keys) return nil;
  NSMutableDictionary *clean = [NSMutableDictionary dictionaryWithObject:adapter forKey:@"adapter"];
  for (NSString *key in keys) {
    id raw = message[key];
    if ([raw isKindOfClass:NSString.class] && [@[@"file", @"project", @"directory"] containsObject:key]) {
      raw = [raw lastPathComponent];
    }
    NSString *value = mz_safe_string(raw, 96);
    if (!value || [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) continue;
    if ([value containsString:@"?"] || [value containsString:@"#"] || [value containsString:@"@"]) continue;
    if ([key isEqual:@"route"] && (![value hasPrefix:@"/"] || [value containsString:@":"] || [value containsString:@"//"])) continue;
    if ([key isEqual:@"host"] && [value rangeOfString:@"^[a-zA-Z0-9.-]+$" options:NSRegularExpressionSearch].location == NSNotFound) continue;
    if ([key isEqual:@"exit_status"] && [value rangeOfString:@"^[0-9]{1,3}$" options:NSRegularExpressionSearch].location == NSNotFound) continue;
    if ([key isEqual:@"command_kind"] && ![@[@"build", @"test", @"vcs", @"database", @"remote", @"other"] containsObject:value]) continue;
    clean[key] = value;
  }
  return clean.count > 1 ? clean : nil;
}

// CFMessagePort releases the data returned by its callback.
static CFDataRef CF_RETURNS_RETAINED mz_receive(CFMessagePortRef port, SInt32 messageID, CFDataRef data, void *context) {
  if (!mz_task_bridge_enabled() || !data || CFDataGetLength(data) > 4096) return NULL;
  NSDictionary *input = [NSJSONSerialization JSONObjectWithData:(__bridge NSData *)data options:0 error:NULL];
  NSDictionary *clean = mz_sanitize_hint(input);
  NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
  if (!clean || !mz_adapter_matches(clean[@"adapter"], front.bundleIdentifier)) return NULL;
  NSMutableDictionary *hint = [clean mutableCopy];
  hint[@"pid"] = @(front.processIdentifier);
  hint[@"stamp"] = @(time(NULL));
  if (![[MZIntent shared] receivedHint:hint]) return NULL;
  return CFDataCreate(NULL, (const UInt8 *)"1", 1);
}

void mz_task_listen(BOOL enabled) {
  static CFMessagePortRef port;
  if (!enabled && port) {
    CFMessagePortInvalidate(port);
    CFRelease(port);
    port = NULL;
  }
  if (!enabled || port) return;
  port = CFMessagePortCreateLocal(NULL, mz_context_port(), mz_receive, NULL, NULL);
  if (port) CFMessagePortSetDispatchQueue(port, dispatch_get_main_queue());
  else mz_jev_log(@"task: unable to open the local context port");
}

static BOOL mz_forward_to(NSDictionary *message, CFStringRef name) {
  NSDictionary *clean = mz_sanitize_hint(message);
  if (!clean) return NO;
  NSData *bytes = [NSJSONSerialization dataWithJSONObject:clean options:0 error:NULL];
  if (!bytes || bytes.length > 4096) return NO;
  CFMessagePortRef port = CFMessagePortCreateRemote(NULL, name);
  if (!port) return NO;
  CFDataRef response = NULL;
  SInt32 result = CFMessagePortSendRequest(port, 1, (__bridge CFDataRef)bytes, 0.1, 0.35,
                                           kCFRunLoopDefaultMode, &response);
  BOOL ok = result == kCFMessagePortSuccess && response && CFDataGetLength(response) == 1;
  if (response) CFRelease(response);
  CFRelease(port);
  return ok;
}

int mz_task_bridge_main(const char *mode) {
  @autoreleasepool {
    NSString *adapter = [NSString stringWithUTF8String:mode];
    if ([adapter hasPrefix:@"chrome-extension://"]) {
      if ([adapter rangeOfString:@"^chrome-extension://[a-p]{32}/$" options:NSRegularExpressionSearch].location == NSNotFound) return 1;
      uint32_t length;
      while (fread(&length, 1, sizeof(length), stdin) == sizeof(length)) {
        @autoreleasepool {
          if (length == 0 || length > 4096) return 1;
          NSMutableData *data = [NSMutableData dataWithLength:length];
          if (fread(data.mutableBytes, 1, length, stdin) != length) return 1;
          NSDictionary *message = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
          BOOL valid = [message isKindOfClass:NSDictionary.class] && [message[@"adapter"] isEqual:@"browser"];
          const char *reply = valid && mz_forward_to(message, mz_context_port()) ? "{\"ok\":true}" : "{\"ok\":false}";
          uint32_t size = (uint32_t)strlen(reply);
          if (fwrite(&size, 1, sizeof(size), stdout) != sizeof(size) ||
              fwrite(reply, 1, size, stdout) != size || fflush(stdout) != 0) return 1;
        }
      }
      return feof(stdin) ? 0 : 1;
    }
    NSDictionary *keys = @{@"zed": @{@"project": @"ZED_WORKTREE_ROOT", @"file": @"ZED_RELATIVE_FILE",
                                     @"symbol": @"ZED_SYMBOL", @"language": @"ZED_LANGUAGE"},
                           @"shell": @{@"project": @"MZ_PROJECT", @"branch": @"MZ_BRANCH", @"directory": @"PWD",
                                        @"exit_status": @"MZ_EXIT_STATUS", @"command_kind": @"MZ_COMMAND_KIND"}}[adapter];
    if (!keys) return 1;
    NSMutableDictionary *hint = [NSMutableDictionary dictionaryWithObject:adapter forKey:@"adapter"];
    for (NSString *key in keys) {
      const char *raw = getenv([keys[key] UTF8String]);
      if (raw && strlen(raw) < 2048) hint[key] = [NSString stringWithUTF8String:raw];
    }
    return mz_forward_to(hint, mz_context_port()) ? 0 : 1;
  }
}

static CFDataRef CF_RETURNS_RETAINED mz_probe_message(CFMessagePortRef port, SInt32 messageID, CFDataRef data, void *context) {
  NSDictionary *message = [NSJSONSerialization JSONObjectWithData:(__bridge NSData *)data options:0 error:NULL];
  if (message.count != 2 || ![message[@"project"] isEqual:@"fixture"]) return NULL;
  return CFDataCreate(NULL, (const UInt8 *)"1", 1);
}

int mz_context_self_check(void) {
  NSDictionary *hint = mz_sanitize_hint(@{@"adapter":@"browser", @"host":@"example.org",
      @"route":@"/path?key=private", @"field":@"email", @"input":@"private",
      @"column":@"token=private-credential", @"pid":@4});
  if (hint.count != 3 || ![hint[@"field"] isEqual:@"email"] || ![hint[@"host"] isEqual:@"example.org"]) return 1;
  if (mz_sanitize_hint(@{@"adapter":@"other", @"project":@"unsafe"}) ||
      mz_sanitize_hint(@{@"adapter":@"shell", @"command_kind":@"cat config"})) return 2;
  if (mz_adapter_matches(@"browser", @"com.apple.Terminal") || !mz_adapter_matches(@"zed", @"dev.zed.Zed")) return 3;
  NSString *name = [@"io.github.chang1o1.MaccyZig.test." stringByAppendingString:NSUUID.UUID.UUIDString];
  CFMessagePortRef port = CFMessagePortCreateLocal(NULL, (__bridge CFStringRef)name, mz_probe_message, NULL, NULL);
  if (!port) return 4;
  CFMessagePortSetDispatchQueue(port, dispatch_queue_create("MaccyZig.test.port", DISPATCH_QUEUE_SERIAL));
  BOOL ok = mz_forward_to(@{@"adapter":@"zed", @"project":@"/tmp/fixture", @"value":@"not forwarded"}, (__bridge CFStringRef)name);
  CFMessagePortInvalidate(port);
  CFRelease(port);
  return ok ? 0 : 5;
}

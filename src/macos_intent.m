#import "macos_intent.h"
#import "macos_images.h"
#import "macos_jev.h"
#import "macos_ocr.h"
#import <ApplicationServices/ApplicationServices.h>
#import <CommonCrypto/CommonHMAC.h>
#import <NaturalLanguage/NaturalLanguage.h>
#import <Vision/Vision.h>

@implementation MZHistoryEntry
@end
@implementation MZIntentPlan
@end

static const NSTimeInterval kTaskLifetime = 600;
static NSString *const kTaskSalt = @"MZTaskLocalSalt";

static int64_t mz_key(NSString *salt, NSString *value) {
  if (!value.length) return 0;
  NSData *bytes = [value.lowercaseString dataUsingEncoding:NSUTF8StringEncoding];
  uint8_t digest[32];
  CCHmac(kCCHmacAlgSHA256, salt.UTF8String, strlen(salt.UTF8String), bytes.bytes, bytes.length, digest);
  int64_t result;
  memcpy(&result, digest, sizeof(result));
  return result;
}

static int64_t mz_token(void) {
  uint64_t value;
  arc4random_buf(&value, sizeof(value));
  return (int64_t)(value & INT64_MAX) ?: 1;
}

static NSString *mz_fields(NSDictionary *frame, NSArray<NSString *> *keys) {
  NSMutableArray *parts = [NSMutableArray array];
  for (NSString *key in keys) {
    NSString *value = frame[key];
    if ([value isKindOfClass:NSString.class] && value.length && ![parts containsObject:value]) [parts addObject:value];
  }
  return [parts componentsJoinedByString:@" "];
}

static NSString *mz_field_name(NSDictionary *frame) {
  return mz_fields(frame, @[@"column", @"field", @"focused_field_label", @"focused_field_identifier", @"identifier",
                            @"focused_field_placeholder", @"focused_field_help"]);
}

// Indexes are stored with the local examples. Append new patterns only.
typedef NS_ENUM(int32_t, MZShape) {
  MZUnknown, MZEmail, MZPhone, MZOrder, MZUser, MZTrace, MZInvoice, MZAddress, MZName,
  MZCompany, MZPicture, MZLink, MZCommand, MZSQL, MZLog, MZFile, MZEnvironment, MZTicket
};

static MZShape mz_label_shape(NSString *text) {
  if (!text.length) return MZUnknown;
  static NSArray<NSRegularExpression *> *patterns;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *pattern in mz_image_strings()[@"fieldPatterns"]) {
      [all addObject:[NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:NULL]];
    }
    patterns = [all copy];
  });
  NSRange range = NSMakeRange(0, text.length);
  for (NSUInteger i = 0; i < patterns.count; i++) {
    if ([patterns[i] firstMatchInString:text options:0 range:range]) return (MZShape)(i + 1);
  }
  return MZUnknown;
}

static MZShape mz_expected(NSDictionary *frame) {
  NSString *prefix = frame[@"text_before_caret"];
  if ([prefix hasSuffix:@"env::var(\""] || [prefix hasSuffix:@"getenv(\""] ||
      [prefix hasSuffix:@"os.environ[\""] || [prefix hasSuffix:@"process.env."]) return MZEnvironment;
  MZShape shape = mz_label_shape(mz_field_name(frame));
  if (shape) return shape;
  for (NSString *key in @[@"query", @"text_before_caret", @"nearby", @"intent", @"screen", @"selected_item"]) {
    shape = mz_label_shape(frame[key]);
    if (shape) return shape;
  }
  if ([frame[@"adapter"] isEqual:@"shell"] || frame[@"text_at_the_end_of_the_view"]) return MZCommand;
  if ([@[@"sql", @"postgresql", @"mysql"] containsObject:[frame[@"language"] lowercaseString]] ||
      [[frame[@"window_document"] pathExtension] isEqual:@"sql"]) return MZSQL;
  return MZUnknown;
}

static MZShape mz_content_shape(NSString *text, NSInteger kind) {
  if (kind == MZ_APP_CONTENT_IMAGE) return MZPicture;
  if (kind == MZ_APP_CONTENT_LINK) return MZLink;
  if (kind == MZ_APP_CONTENT_FILE) return MZFile;
  static NSArray *patterns;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    patterns = @[
      @[@"^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$", @(MZEmail)],
      @[@"^\\+?[0-9][0-9 ()-]{6,18}$", @(MZPhone)],
      @[@"^https?://", @(MZLink)], @[@"^(?:/|~/)\\S+$", @(MZFile)],
      @[@"^[A-Z][A-Z0-9]*_[A-Z0-9_]+$", @(MZEnvironment)],
      @[@"(?i)^\\s*(?:SELECT|UPDATE|INSERT INTO|DELETE FROM|WITH|ALTER TABLE|EXPLAIN)\\s", @(MZSQL)],
      @[@"(?i)\\b(?:error|panic|fatal|exception|traceback|stacktrace)\\b", @(MZLog)],
      @[@"^(?:\\$ |\\./|[a-z][\\w.-]*\\s+.*(?:--?[a-zA-Z]\\w*|\\|\\s*\\w|&&\\s*\\w))", @(MZCommand)],
      @[@"(?i)^[a-f0-9]{16,32}$", @(MZTrace)]
    ];
    NSMutableArray *compiled = [NSMutableArray array];
    for (NSArray *pair in patterns) {
      [compiled addObject:@[[NSRegularExpression regularExpressionWithPattern:pair[0] options:0 error:NULL], pair[1]]];
    }
    patterns = [compiled copy];
  });
  for (NSArray *pair in patterns) {
    if ([pair[0] firstMatchInString:text options:0 range:NSMakeRange(0, text.length)]) return [pair[1] intValue];
  }
  return MZUnknown;
}

static NSString *mz_page_name(NSDictionary *frame) {
  // Prefer stable identities. Unread counters and edited-file decorations
  // change while the person is looking for something in another app.
  if (frame[@"conversation"]) return mz_fields(frame, @[@"host", @"project", @"conversation"]);
  if (frame[@"host"] && frame[@"route"]) return mz_fields(frame, @[@"host", @"route"]);
  if (frame[@"file"]) return mz_fields(frame, @[@"project", @"file"]);
  if (frame[@"window_document"]) return frame[@"window_document"];
  if (frame[@"directory"]) return mz_fields(frame, @[@"project", @"directory", @"branch"]);
  NSString *title = frame[@"window_title"] ?: @"";
  return [title stringByReplacingOccurrencesOfString:@"^\\s*(?:\\(\\d+\\)|\\[\\d+\\]|[•*])\\s*" withString:@""
                                              options:NSRegularExpressionSearch range:NSMakeRange(0, title.length)];
}

static MZTaskEvent mz_scope(NSDictionary *frame, NSString *salt) {
  MZTaskEvent event = {0};
  NSString *app = frame[@"app_bundle_id"];
  if (!app.length) return event;
  NSString *document = frame[@"window_document"];
  NSString *site = frame[@"project"] ?: frame[@"host"] ?: [NSURLComponents componentsWithString:document ?: @""].host;
  if (!site.length && ([document hasPrefix:@"~/"] || [document hasPrefix:@"/"])) site = document.stringByDeletingLastPathComponent;
  NSString *page = mz_page_name(frame);
  NSString *field = mz_field_name(frame);
  if (field.length && frame[@"conversation"]) field = [NSString stringWithFormat:@"%@/%@", frame[@"conversation"], field];
  event.app = mz_key(salt, app);
  if (site.length) event.site = mz_key(salt, [NSString stringWithFormat:@"%@/%@", frame[@"project"] ? @"project" : @"site", site]);
  if (page.length) event.page = mz_key(salt, [NSString stringWithFormat:@"%@/%@/%@", app, site ?: @"", page]);
  if (field.length) event.field = mz_key(salt, [NSString stringWithFormat:@"%@/%@/%@", app, site ?: page, field]);
  event.shape = mz_expected(frame);
  return event;
}

static NSSet<NSString *> *mz_words(NSString *value) {
  NSMutableSet *words = [NSMutableSet set];
  NSString *text = value.lowercaseString;
  [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByWords
                       usingBlock:^(NSString *word, NSRange range, NSRange total, BOOL *stop) {
    if (word.length >= 3 && ![@[@"the",@"and",@"this",@"that",@"for",@"from",@"https",@"http",@"www",@"com",@"app",@"image"] containsObject:word]) {
      [words addObject:word];
    }
    if (words.count == 36) *stop = YES;
  }];
  return words;
}

static NSSet *mz_identifiers(NSString *text) {
  static NSRegularExpression *pattern;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    pattern = [NSRegularExpression regularExpressionWithPattern:@"(?i)(?<![0-9])(?:[a-z]{2,12}-)?[0-9]{3,18}(?![0-9])|\\b[a-f0-9]{16,32}\\b"
                                                       options:0 error:NULL];
  });
  NSMutableSet *ids = [NSMutableSet set];
  for (NSTextCheckingResult *match in [pattern matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
    [ids addObject:[text substringWithRange:match.range].lowercaseString];
  }
  return ids;
}

// Vectors are normalized once. Never compare different language models.
static NSData *mz_vector(NSString *text) {
  if (text.length < 5) return nil;
  BOOL chinese = [text rangeOfString:@"[\\u3400-\\u9fff]" options:NSRegularExpressionSearch].location != NSNotFound;
  static NLEmbedding *en, *zh;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    en = [NLEmbedding sentenceEmbeddingForLanguage:NLLanguageEnglish];
    zh = [NLEmbedding sentenceEmbeddingForLanguage:NLLanguageSimplifiedChinese];
  });
  NLEmbedding *model = chinese ? zh : en;
  if (!model.dimension) return nil;
  NSMutableData *bytes = [NSMutableData dataWithLength:(model.dimension + 1) * sizeof(float)];
  float *vector = bytes.mutableBytes;
  vector[0] = chinese ? 1 : 0;
  if (![model getVector:vector + 1 forString:text]) return nil;
  float norm = 0;
  for (NSUInteger i = 1; i <= model.dimension; i++) norm += vector[i] * vector[i];
  if (!isfinite(norm) || norm < 1e-12) return nil;
  float scale = 1.0f / sqrtf(norm);
  for (NSUInteger i = 1; i <= model.dimension; i++) vector[i] *= scale;
  return bytes;
}

static double mz_semantic_score(NSData *query, NSData *entry) {
  if (!query || query.length != entry.length) return 0;
  const float *a = query.bytes, *b = entry.bytes;
  if (a[0] != b[0]) return 0;
  float dot = 0;
  for (NSUInteger i = 1; i < query.length / sizeof(float); i++) dot += a[i] * b[i];
  return MAX(0, MIN(1, (dot - 0.55) / 0.4)) * 3;
}

@interface MZEvidence : NSObject
@property(nonatomic, strong) NSSet *words;
@property(nonatomic, strong) NSSet *identifiers;
@property(nonatomic) MZShape shape;
@property(nonatomic, strong) NSData *vector;
@property(nonatomic, copy) NSString *text;
@property(nonatomic, copy) NSString *origin;
@property(nonatomic, weak) MZImageInfo *image;
@property(nonatomic, strong) VNFeaturePrintObservation *print;
@end
@implementation MZEvidence
@end

static MZEvidence *mz_evidence(MZHistoryEntry *entry, MZImageInfo *image) {
  MZEvidence *item = [MZEvidence new];
  NSString *content = entry.title ?: @"";
  if (image) {
    NSString *text = image.text;
    if (text.length > 240) text = [text substringToIndex:240];
    content = [NSString stringWithFormat:@"%@ %@", image.tags ?: @"", text ?: @""];
    item.print = image.featurePrint;
  }
  item.shape = mz_content_shape(content, entry.contentKind);
  if (!item.shape && [@[@"com.apple.Terminal", @"com.googlecode.iterm2", @"com.mitchellh.ghostty", @"io.appmakes.otty"]
                         containsObject:entry.app ?: @""] && [content containsString:@" "] && ![content containsString:@"\n"]) {
    item.shape = MZCommand;
  }
  item.text = content;
  item.origin = entry.sourceContext;
  item.image = image;
  NSString *search = [NSString stringWithFormat:@"%@ %@", content, entry.sourceContext ?: @""];
  item.words = mz_words(search);
  item.identifiers = mz_identifiers(search);
  return item;
}

@interface MZPreference : NSObject
@property(nonatomic) double habit;
@property(nonatomic) double sequence;
@property(nonatomic) double rejection;
@property(nonatomic) BOOL used;
@property(nonatomic) BOOL copied;
@property(nonatomic) MZTaskEvent source;
@end
@implementation MZPreference
@end

static MZPreference *mz_preference(NSMutableDictionary *map, int64_t item) {
  MZPreference *p = map[@(item)];
  if (!p) map[@(item)] = p = [MZPreference new];
  return p;
}

static BOOL mz_same_page(MZTaskEvent a, MZTaskEvent b) {
  return a.page && a.page == b.page;
}

// The newest event is first. Deliberate overrides carry more weight than
// accepting a highlight. A failed write never counts as a successful reuse.
static NSDictionary *mz_preferences(NSData *events, MZTaskEvent target, int64_t now, MZTaskEvent *previous) {
  NSMutableDictionary *map = [NSMutableDictionary dictionary];
  const MZTaskEvent *log = events.bytes;
  NSUInteger count = events.length / sizeof(*log);
  for (NSUInteger i = 0; i < count; i++) {
    MZTaskEvent e = log[i];
    if (e.stage == MZ_TASK_COPY) {
      MZPreference *p = mz_preference(map, e.item);
      if (!p.copied) { p.source = e; p.copied = YES; }
      continue;
    }
    if (e.app != target.app || e.stage < MZ_TASK_POSTED || e.stamp > now) continue;
    BOOL field = target.field && target.field == e.field;
    BOOL page = mz_same_page(target, e);
    if (target.site && e.site && target.site != e.site) continue;
    BOOL site = target.site && target.site == e.site;
    BOOL recent = now - e.stamp < 180 && (page || (!target.page && !e.page && field));
    if (recent && !previous->item) *previous = e;
    MZPreference *p = mz_preference(map, e.item);
    if (recent) p.used = YES;
    double decay = 1.0 / (1.0 + (now - e.stamp) / (86400.0 * 14));
    double weight = decay * (e.manual ? 1.0 : 0.45) * (e.stage == MZ_TASK_OBSERVED ? 1.2 : 1.0);
    double relevance = field ? 6 : page ? 3 : site ? 1.5 : 0.4;
    double cap = field ? 16 : page ? 9 : 4;
    if (p.habit < cap) p.habit = MIN(cap, p.habit + relevance * weight);
    if (e.previous && e.previous == previous->item && (page || site)) {
      p.sequence = MIN(12, p.sequence + weight * 6);
    }
    if (e.rejected && (field || page)) mz_preference(map, e.rejected).rejection += weight * 8;
  }
  return map;
}

@interface MZMatch : NSObject
@property(nonatomic) int64_t row;
@property(nonatomic) double score;
@property(nonatomic, copy) NSString *reason;
@property(nonatomic) BOOL anchored;
@property(nonatomic) BOOL pinned;
@property(nonatomic) BOOL task;
@property(nonatomic) BOOL habitual;
@end
@implementation MZMatch
@end

static MZIntentPlan *mz_rank(NSArray<MZHistoryEntry *> *rows, NSDictionary<NSString *, MZEvidence *> *features,
                            NSDictionary *frame, NSDictionary *copies, NSData *events, NSString *salt, int64_t now) {
  MZIntentPlan *plan = [MZIntentPlan new];
  plan.created = NSProcessInfo.processInfo.systemUptime;
  if (!frame || !frame[@"app_bundle_id"]) { plan.blocked = YES; return plan; }
  plan.frame = frame;
  plan.pid = [frame[@"pid"] intValue];
  MZTaskEvent target = mz_scope(frame, salt);
  MZTaskEvent previous = {0};
  NSDictionary *learned = mz_preferences(events, target, now, &previous);
  NSString *subject = mz_fields(frame, @[@"query", @"nearby", @"intent", @"screen", @"text_before_caret",
      @"text_after_caret", @"text_the_paste_would_replace", @"selected_item", @"column", @"row",
      @"symbol", @"branch", @"file", @"group", @"project", @"conversation", @"directory", @"command_kind", @"diagnostic",
      @"window_title", @"window_document"]);
  NSSet *words = mz_words(subject);
  NSSet *identifiers = mz_identifiers(subject);
  NSData *queryVector = frame[@"vector"];
  NSString *group = nil;
  VNFeaturePrintObservation *reference = frame[@"screen_print"];
  for (MZHistoryEntry *entry in rows) {
    if (entry.rowID != previous.item) continue;
    group = copies[entry.contentHash][@"record"];
    if (!reference) reference = features[entry.contentHash].print;
    break;
  }

  NSMutableArray<MZMatch *> *matches = [NSMutableArray array];
  NSMutableDictionary *hashes = [NSMutableDictionary dictionary];
  NSMutableDictionary *reasons = [NSMutableDictionary dictionary];
  int64_t left = [frame[@"left"] longLongValue], returned = [frame[@"returned"] longLongValue];
  for (MZHistoryEntry *entry in rows) {
    @autoreleasepool {
      if (!entry.contentHash.length || !entry.title.length || mz_jev_looks_like_secret(entry.title)) continue;
      MZEvidence *evidence = features[entry.contentHash];
      if (!evidence) continue;
      MZPreference *pref = learned[@(entry.rowID)];
      NSDictionary *copy = copies[entry.contentHash];
      MZTaskEvent source = pref ? pref.source : (MZTaskEvent){0};
      if (source.stamp < entry.copiedAt) source = (MZTaskEvent){0};
      MZShape label = [copy[@"shape"] intValue] ?: source.shape;
      MZShape actual = entry.contentKind == MZ_APP_CONTENT_TEXT ? label ?: evidence.shape : evidence.shape;
      BOOL fieldMatch = target.shape && target.shape == actual;
      BOOL keyMatch = identifiers.count && [identifiers intersectsSet:evidence.identifiers];
      BOOL keyConflict = identifiers.count && evidence.identifiers.count && !keyMatch;
      BOOL sameProject = target.site && (target.site == source.site || [copy[@"site"] longLongValue] == target.site);
      BOOL samePage = mz_same_page(target, source) || (target.page && [copy[@"page"] longLongValue] == target.page);
      BOOL sameRecord = group.length && [group isEqual:copy[@"record"]];
      BOOL gathered = left && returned && entry.copiedAt >= left && entry.copiedAt <= returned && copy != nil;
      BOOL recent = entry.copiedAt <= now && now - entry.copiedAt < 120;
      NSUInteger common = 0;
      for (NSString *word in words) {
        if ([evidence.words containsObject:word] || [copy[@"words"] containsObject:word]) common++;
        if (common == 5) break;
      }
      double visual = 0;
      if (reference && evidence.print && reference != evidence.print &&
          reference.requestRevision == evidence.print.requestRevision) {
        float distance = 0;
        if ([reference computeDistance:&distance toFeaturePrintObservation:evidence.print error:NULL]) {
          visual = MAX(0, 1 - distance) * 4;
        }
      }
      double similarity = mz_semantic_score(queryVector, evidence.vector);
      double score = (recent ? 1.5 : 0) + (entry.pinned ? 0.6 : 0) + MIN(1.0, log1p(MAX(0, entry.copyCount)) * 0.2);
      score += pref.habit + pref.sequence - MIN(18, pref.rejection);
      score += samePage ? 5 : sameProject ? 3 : 0;
      score += gathered ? 5 : 0;
      score += sameRecord ? 7 : group.length && copy[@"record"] ? -5 : 0;
      score += common * 1.6 + similarity + visual;
      if (keyMatch) score += 13;
      if (keyConflict) score -= 12;
      if (fieldMatch) score += label ? 14 : 10;
      else if (target.shape && actual) score -= 8;
      if (pref.used && !fieldMatch) score -= 8;
      if (pref.used && previous.field != target.field) score -= 7;
      if (entry.contentBytes > 1024 && target.shape && target.shape != MZLog &&
          target.shape != MZPicture && target.shape != MZSQL) score -= 4;
      MZMatch *match = [MZMatch new];
      match.row = entry.rowID;
      match.score = score;
      match.anchored = !keyConflict && (!target.shape || !actual || fieldMatch) &&
          (keyMatch || fieldMatch || pref.habit >= 9 || pref.sequence >= 7 || (sameRecord && !pref.used));
      match.pinned = entry.pinned;
      match.habitual = pref.habit + pref.sequence >= 3;
      match.task = gathered || samePage || sameProject || sameRecord;
      match.reason = keyMatch ? @"Same identifier" : fieldMatch && label ? @"Same field label" :
          sameRecord ? @"Same record" : pref.sequence >= 4 ? @"Next in sequence" :
          fieldMatch ? @"Fits this field" : pref.habit >= 3 ? @"Used here before" :
          gathered ? @"Collected for this task" : samePage ? @"Same page" :
          sameProject ? @"Same project" : visual > 1 ? @"Similar image" : common || similarity > 1 ? @"Related content" : @"Recent history";
      [matches addObject:match];
      hashes[@(entry.rowID)] = entry.contentHash;
      reasons[@(entry.rowID)] = match.reason;
    }
  }
  NSArray<MZMatch *> *ranked = [matches sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(MZMatch *a, MZMatch *b) {
    return a.score > b.score ? NSOrderedAscending : a.score < b.score ? NSOrderedDescending : NSOrderedSame;
  }];
  NSMutableOrderedSet *shortlist = [NSMutableOrderedSet orderedSet];
  for (MZMatch *m in matches) {
    [shortlist addObject:@(m.row)];
    if (shortlist.count == 3) break;
  }
  // Reserve room for intent, learned reuse and a relevant favorite. The
  // original default stays first so the displacement gate stays meaningful.
  BOOL task = NO, habitual = NO, pinned = NO;
  for (MZMatch *m in ranked) {
    if (m.score < 2) break;
    if ((!task && m.task) || (!habitual && m.habitual) || (!pinned && m.pinned)) {
      [shortlist addObject:@(m.row)];
      task |= m.task;
      habitual |= m.habitual;
      pinned |= m.pinned;
    }
  }
  for (MZMatch *m in ranked) {
    if (shortlist.count >= 12) break;
    [shortlist addObject:@(m.row)];
  }
  MZMatch *best = ranked.firstObject;
  double second = ranked.count > 1 ? ranked[1].score : 0;
  if (best.anchored && best.score >= 10 && best.score - second >= 4) plan.pick = best.row;
  NSMutableArray *marks = [NSMutableArray array];
  for (MZMatch *m in ranked) {
    if (marks.count == 2 || m.score < 5) break;
    if (m.row != plan.pick) [marks addObject:@(m.row)];
  }
  plan.marks = marks;
  plan.shortlist = shortlist.array;
  NSMutableDictionary *selected = [NSMutableDictionary dictionary], *labels = [NSMutableDictionary dictionary];
  for (NSNumber *row in shortlist) {
    selected[row] = hashes[row];
    labels[row] = reasons[row];
  }
  plan.hashes = selected;
  plan.reasons = labels;
  return plan;
}


static MZEvidence *mz_index_item(NSMutableDictionary *index, MZHistoryEntry *entry, MZImageInfo *image) {
  if (!entry.contentHash.length || mz_jev_looks_like_secret(entry.title)) return nil;
  MZEvidence *item = index[entry.contentHash];
  if (!item || item.image != image || ![item.origin ?: @"" isEqual:entry.sourceContext ?: @""]) {
    item = mz_evidence(entry, image);
    index[entry.contentHash] = item;
  }
  return item;
}

static NSDictionary *mz_return_context(NSDictionary *frame, NSArray *visits, int64_t now) {
  NSString *page = mz_page_name(frame);
  if (!page.length) return frame;
  for (NSDictionary *visit in visits.reverseObjectEnumerator) {
    if (![frame[@"app_bundle_id"] isEqual:visit[@"app_bundle_id"]] || ![page isEqual:mz_page_name(visit)]) continue;
    int64_t left = [visit[@"left"] longLongValue];
    if (left > now || now - left > kTaskLifetime) continue;
    NSMutableDictionary *result = [frame mutableCopy];
    result[@"left"] = @(left);
    result[@"returned"] = @(now);
    NSString *intent = mz_fields(visit, @[@"nearby", @"column", @"focused_field_label", @"selected_item"]);
    if (intent.length) result[@"intent"] = intent;
    return result;
  }
  return frame;
}

@interface MZIntent ()
- (void)focusChanged;
- (void)layoutChanged;
- (void)prepare;
@end

static void mz_focus_change(AXObserverRef observer, AXUIElementRef element, CFStringRef notification, void *refcon) {
  MZIntent *memory = (__bridge MZIntent *)refcon;
  if (CFEqual(notification, kAXLayoutChangedNotification)) [memory layoutChanged];
  else [memory focusChanged];
}

@implementation MZIntent {
  dispatch_queue_t _ax, _ranking, _receipts;
  AXObserverRef _observer;
  NSRunningApplication *_active;
  NSDictionary *_current, *_hint;
  NSMutableArray<NSDictionary *> *_visits;
  NSMutableDictionary<NSString *, NSDictionary *> *_copies;
  NSMutableDictionary<NSNumber *, NSDictionary *> *_pending;
  NSMutableDictionary<NSString *, MZEvidence *> *_index;
  NSArray<MZHistoryEntry *> *_history;
  NSDictionary *_images;
  NSData *_events;
  NSString *_salt;
  MZIntentPlan *_prepared;
  NSUInteger _generation, _focusVersion, _historyVersion, _predictionVersion;
  NSInteger _preparedChange;
  NSTimeInterval _lastLayoutChange;
  NSTimer *_expiration;
}

+ (instancetype)shared {
  static MZIntent *memory;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ memory = [MZIntent new]; });
  return memory;
}

- (instancetype)init {
  if ((self = [super init])) {
    _ax = dispatch_queue_create("MaccyZig.context", DISPATCH_QUEUE_SERIAL);
    _ranking = dispatch_queue_create("MaccyZig.ranking", DISPATCH_QUEUE_SERIAL);
    _receipts = dispatch_queue_create("MaccyZig.receipts", DISPATCH_QUEUE_SERIAL);
    _visits = [NSMutableArray array];
    _copies = [NSMutableDictionary dictionary];
    _pending = [NSMutableDictionary dictionary];
    _index = [NSMutableDictionary dictionary];
    _events = [NSData data];
  }
  return self;
}

- (NSString *)salt {
  if (!_salt) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    _salt = [defaults stringForKey:kTaskSalt];
    if (!_salt.length) {
      _salt = NSUUID.UUID.UUIDString;
      if (mz_task_learns()) [defaults setObject:_salt forKey:kTaskSalt];
    }
  }
  return _salt;
}

- (void)startExpiration {
  if (!_expiration) {
    _expiration = [NSTimer scheduledTimerWithTimeInterval:15 repeats:YES block:^(NSTimer *timer) {
      [self expire];
    }];
  }
}

- (void)expire {
  int64_t now = time(NULL);
  for (NSDictionary *visit in [_visits copy]) {
    if (now - [visit[@"left"] longLongValue] >= kTaskLifetime) [_visits removeObjectIdenticalTo:visit];
  }
  for (NSString *hash in _copies.allKeys) {
    if (now - [_copies[hash][@"stamp"] longLongValue] >= kTaskLifetime) [_copies removeObjectForKey:hash];
  }
  if (now - [_current[@"stamp"] longLongValue] >= kTaskLifetime) { _current = nil; _prepared = nil; }
  if (now - [_hint[@"stamp"] longLongValue] > 90) _hint = nil;
  for (NSNumber *key in _pending.allKeys) {
    if (now - [self->_pending[key][@"stamp"] longLongValue] > 5) [_pending removeObjectForKey:key];
  }
  if (!mz_task_learns()) {
    const MZTaskEvent *items = _events.bytes;
    NSUInteger n = 0;
    while (n < _events.length / sizeof(*items) && now - items[n].stamp < kTaskLifetime) n++;
    if (n * sizeof(*items) < _events.length) _events = [_events subdataWithRange:NSMakeRange(0, n * sizeof(*items))];
  }
}

- (void)pause {
  _focusVersion++;
  _predictionVersion++;
  if (_observer) {
    CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(_observer), kCFRunLoopCommonModes);
    CFRelease(_observer);
    _observer = NULL;
  }
}

- (void)reset {
  [self pause];
  _generation++;
  _historyVersion++;
  [_expiration invalidate];
  _expiration = nil;
  _active = nil;
  _current = nil;
  _hint = nil;
  _prepared = nil;
  _history = nil;
  _images = nil;
  _salt = nil;
  _events = [NSData data];
  [_visits removeAllObjects];
  [_copies removeAllObjects];
  dispatch_async(_ranking, ^{ [self->_index removeAllObjects]; });
  [_pending removeAllObjects];
  mz_task_change_owner(nil, nil);
}

- (void)forget:(void (^)(BOOL))completion {
  [self reset];
  dispatch_async(mz_db_queue(), ^{
    BOOL ok = mz_task_forget() != 0;
    dispatch_async(dispatch_get_main_queue(), ^{
      completion(ok);
    });
  });
}

- (void)leave {
  if (!_current) return;
  NSMutableDictionary *visit = [_current mutableCopy];
  visit[@"left"] = @(time(NULL));
  [visit removeObjectsForKeys:@[@"intent", @"returned", @"screen", @"text_before_caret", @"text_after_caret", @"focus_handle"]];
  [_visits addObject:visit];
  if (_visits.count > 16) [_visits removeObjectAtIndex:0];
  _current = nil;
}

- (void)activate:(NSRunningApplication *)app {
  if (!mz_task_enabled() || !app || app.processIdentifier == getpid()) return;
  [self pause];
  [self expire];
  [self startExpiration];
  if (_active.processIdentifier != app.processIdentifier) {
    [self leave];
    _hint = nil;
    _prepared = nil;
  }
  _active = app;
  pid_t pid = app.processIdentifier;
  NSUInteger generation = _generation;
  if (AXIsProcessTrusted()) {
    dispatch_async(_ax, ^{
      AXObserverRef observer = NULL;
      if (AXObserverCreate(pid, mz_focus_change, &observer) != kAXErrorSuccess || !observer) return;
      AXUIElementRef target = AXUIElementCreateApplication(pid);
      if (target) {
        AXUIElementSetMessagingTimeout(target, 0.1);
        for (NSString *event in @[(__bridge id)kAXFocusedUIElementChangedNotification,
                                  (__bridge id)kAXSelectedChildrenChangedNotification,
                                  (__bridge id)kAXTitleChangedNotification,
                                  (__bridge id)kAXLayoutChangedNotification,
                                  (__bridge id)kAXFocusedWindowChangedNotification,
                                  (__bridge id)kAXSelectedCellsChangedNotification,
                                  (__bridge id)kAXSelectedRowsChangedNotification]) {
          AXObserverAddNotification(observer, target, (__bridge CFStringRef)event, (__bridge void *)self);
        }
        CFRelease(target);
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        if (generation != self->_generation || self->_active.processIdentifier != pid || self->_observer ||
            NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != pid) {
          CFRelease(observer);
          return;
        }
        self->_observer = observer;
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopCommonModes);
      });
    });
  }
  [self focusChanged];
}

- (NSDictionary *)augment:(NSDictionary *)frame pid:(pid_t)pid {
  if (!frame || !frame[@"app_bundle_id"]) return nil;
  NSMutableDictionary *result = [frame mutableCopy];
  int64_t now = time(NULL);
  result[@"pid"] = @(pid);
  result[@"stamp"] = @(now);
  NSString *document = frame[@"window_document"];
  NSURLComponents *url = document ? [NSURLComponents componentsWithString:document] : nil;
  NSString *host = url.host;
  BOOL matchesHost = !_hint[@"host"] || !host || [host.lowercaseString isEqual:_hint[@"host"]];
  if (matchesHost && [_hint[@"pid"] intValue] == pid && now - [_hint[@"stamp"] longLongValue] <= 90) {
    [result addEntriesFromDictionary:_hint];
    result[@"stamp"] = @(now);
  }
  NSString *hostName = host ?: result[@"host"];
  if ([hostName.lowercaseString isEqual:@"github.com"]) {
    NSString *path = result[@"route"] ?: url.path;
    NSArray *parts = path.pathComponents;
    if (parts.count >= 3) {
      result[@"project"] = parts[2];
      if (parts.count >= 5 && [@[@"issues", @"pull", @"discussions"] containsObject:parts[3]]) {
        result[@"conversation"] = [NSString stringWithFormat:@"%@/%@/%@/%@", parts[1], parts[2], parts[3], parts[4]];
      }
    }
  }
  if ([result[@"adapter"] isEqual:@"shell"] && [result[@"exit_status"] integerValue] != 0) {
    result[@"diagnostic"] = @"last command failed";
  }
  return result;
}

- (void)layoutChanged {
  // Chats can receive a new question without moving the caret. Ignore
  // layout storms and never subscribe to every field value change.
  NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
  if (now - _lastLayoutChange < 2) return;
  _lastLayoutChange = now;
  [self focusChanged];
}

- (void)focusChanged {
  if (!_active || !mz_task_enabled()) return;
  NSUInteger version = ++_focusVersion;
  _prepared = nil;
  pid_t pid = _active.processIdentifier;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 85 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    if (self->_focusVersion != version) return;
    dispatch_async(self->_ax, ^{
      if (!mz_task_enabled() || NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != pid) return;
      NSDictionary *raw = mz_task_ax_frame(pid, NO, nil);
      dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_focusVersion != version || NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != pid) return;
        NSDictionary *frame = [self augment:raw pid:pid];
        if (!frame) { self->_current = nil; return; }
        if (self->_current && ![mz_page_name(frame) isEqual:mz_page_name(self->_current)]) [self leave];
        int64_t returned = [self->_current[@"returned"] longLongValue] ?: time(NULL);
        self->_current = mz_return_context(frame, self->_visits, returned);
        [self prepare];
      });
    });
  });
}

- (BOOL)receivedHint:(NSDictionary *)hint {
  if (!mz_task_bridge_enabled() || [hint[@"pid"] intValue] != _active.processIdentifier) return NO;
  _hint = hint;
  [self focusChanged];
  return YES;
}

- (void)reloadEvents {
  if (!mz_task_learns()) return;
  NSUInteger generation = _generation;
  dispatch_async(mz_db_queue(), ^{
    NSMutableData *data = [NSMutableData dataWithLength:MZ_TASK_MAX_EVENTS * sizeof(MZTaskEvent)];
    int count = mz_task_load(data.mutableBytes, MZ_TASK_MAX_EVENTS);
    if (count < 0) { mz_jev_log(@"task history unavailable"); return; }
    data.length = count * sizeof(MZTaskEvent);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (generation == self->_generation) self->_events = data;
    });
  });
}

- (void)record:(MZTaskEvent)event hash:(NSString *)hash {
  if (mz_task_learns()) {
    dispatch_async(mz_db_queue(), ^{
      if (!mz_task_save(&event, hash.UTF8String)) mz_jev_log(@"task: skipped stale or unavailable item");
    });
    [self reloadEvents];
  } else if (event.stage != MZ_TASK_COPY) {
    NSMutableData *data = [NSMutableData dataWithBytes:&event length:sizeof(event)];
    [data appendData:_events];
    data.length = MIN(data.length, 128 * sizeof(event));
    _events = data;
  }
}

- (void)noteCopy:(NSString *)hash title:(NSString *)title kind:(NSInteger)kind context:(NSDictionary *)context {
  if (!mz_task_enabled() || kind == MZ_APP_CONTENT_OTHER) return;
  [self startExpiration];
  NSUInteger generation = _generation;
  pid_t pid = [context[@"pid"] intValue];
  NSDictionary *snapshot = [_current[@"pid"] intValue] == pid ? _current : nil;
  if (!snapshot && pid) {
    for (NSDictionary *visit in _visits.reverseObjectEnumerator) {
      if ([visit[@"pid"] intValue] == pid && time(NULL) - [visit[@"left"] longLongValue] < 3) { snapshot = visit; break; }
    }
  }
  dispatch_async(_ax, ^{
    if (!mz_task_enabled()) return;
    BOOL active = pid > 0 && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == pid;
    NSDictionary *read = active ? mz_task_ax_frame(pid, NO, title) : snapshot ?: context;
    if (!read) return;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self->_generation != generation || !mz_task_enabled()) return;
      NSDictionary *frame = [self augment:read pid:pid] ?: read;
      MZTaskEvent source = mz_scope(frame, self.salt);
      source.token = mz_token();
      source.stamp = time(NULL);
      source.stage = MZ_TASK_COPY;
      NSString *prefix = mz_fields(frame, @[@"column", @"field", @"copy_prefix", @"focused_field_label", @"focused_field_identifier"]);
      source.shape = mz_label_shape(prefix);
      NSString *record = mz_fields(frame, @[@"row", @"group", @"record"]);
      NSMutableDictionary *copy = [@{@"stamp": @(source.stamp), @"site": @(source.site), @"page": @(source.page),
                                      @"shape": @(source.shape),
                                      @"words": mz_words(mz_fields(frame, @[@"column", @"copy_prefix", @"copy_suffix",
                                          @"row", @"nearby", @"window_title", @"file", @"symbol", @"branch"]))} mutableCopy];
      if (record.length) copy[@"record"] = @(mz_key(self.salt, [NSString stringWithFormat:@"%lld/%@", source.page, record])).stringValue;
      self->_copies[hash] = copy;
      [self prepare];
      BOOL readLabel = active && mz_task_copy_labels() && [frame[@"copy_allowed"] boolValue] &&
          !source.shape && kind == MZ_APP_CONTENT_TEXT && title.length >= 3 && title.length <= 80 &&
          ![title containsString:@"\n"] && NSProcessInfo.processInfo.systemUptime - [context[@"stamp"] doubleValue] < 1.0;
      if (!readLabel) { [self record:source hash:hash]; return; }
      NSValue *selection = frame[@"selection_box"];
      mz_ocr_copy_label(pid, [context[@"change"] integerValue], selection ? selection.rectValue : CGRectNull,
                        title, ^(NSString *label) {
        // Only a fixed field category survives this read, never the screenshot.
        MZShape shape = mz_label_shape(label);
        dispatch_async(dispatch_get_main_queue(), ^{
          if (self->_generation != generation || self->_copies[hash] != copy) return;
          MZTaskEvent event = source;
          if (shape && mz_task_copy_labels()) {
            event.shape = shape;
            NSMutableDictionary *updated = [copy mutableCopy];
            updated[@"shape"] = @(shape);
            self->_copies[hash] = updated;
            [self prepare];
          }
          [self record:event hash:hash];
        });
      });
    });
  });
}


// Build semantic vectors in small batches so a new prediction can jump in
// between batches, even when the user has a large imported history.
- (void)indexFrom:(NSUInteger)start version:(NSUInteger)version {
  if (version != _historyVersion || start >= _history.count) return;
  NSArray *rows = _history;
  NSDictionary *images = _images;
  NSUInteger end = MIN(start + 6, rows.count);
  dispatch_async(_ranking, ^{
    @autoreleasepool {
      for (NSUInteger i = start; i < end; i++) {
        MZHistoryEntry *row = rows[i];
        if (!row.contentHash.length) continue;
        MZEvidence *item = mz_index_item(self->_index, row, images[row.contentHash]);
        if (item && !item.vector && item.text.length >= 5) item.vector = mz_vector(item.text);
      }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if (end < rows.count) [self indexFrom:end version:version];
      else if (version == self->_historyVersion) [self prepare];
    });
  });
}

- (void)setHistory:(NSArray<MZHistoryEntry *> *)rows images:(NSDictionary *)images {
  if (!mz_task_enabled()) return;
  [self startExpiration];
  _history = [rows copy];
  _images = [images copy];
  _prepared = nil;
  NSSet *valid = [NSSet setWithArray:[rows valueForKey:@"contentHash"]];
  for (NSString *key in _copies.allKeys) if (![valid containsObject:key]) [_copies removeObjectForKey:key];
  dispatch_async(_ranking, ^{
    for (NSString *key in self->_index.allKeys) if (![valid containsObject:key]) [self->_index removeObjectForKey:key];
  });
  [self reloadEvents];
  [self indexFrom:0 version:++_historyVersion];
  [self prepare];
}

- (void)rank:(NSArray<MZHistoryEntry *> *)rows images:(NSDictionary *)images frame:(NSDictionary *)frame
       ready:(void (^)(MZIntentPlan *))ready {
  NSDictionary *copies = [_copies copy];
  NSData *events = _events;
  NSString *salt = self.salt;
  NSUInteger generation = _generation;
  dispatch_async(_ranking, ^{
    @autoreleasepool {
      for (MZHistoryEntry *row in rows) {
        if (row.contentHash) mz_index_item(self->_index, row, images[row.contentHash]);
      }
      NSMutableDictionary *input = [frame mutableCopy];
      NSString *subject = mz_fields(frame, @[@"query", @"focused_field_label", @"column", @"nearby",
                                              @"intent", @"text_before_caret", @"symbol"]);
      if (subject.length) input[@"vector"] = mz_vector(subject);
      MZIntentPlan *plan = mz_rank(rows, self->_index, input, copies, events, salt, time(NULL));
      dispatch_async(dispatch_get_main_queue(), ^{
        if (generation == self->_generation && mz_task_enabled()) ready(plan);
      });
    }
  });
}

- (void)prepare {
  if (!_history.count || !_current || !_active || !mz_task_enabled()) return;
  NSUInteger version = _focusVersion, history = _historyVersion;
  NSInteger change = NSPasteboard.generalPasteboard.changeCount;
  [self rank:_history images:_images frame:_current ready:^(MZIntentPlan *plan) {
    if (self->_focusVersion == version && self->_historyVersion == history) {
      self->_prepared = plan;
      self->_preparedChange = change;
    }
  }];
}

- (MZIntentPlan *)preparedFor:(pid_t)pid {
  if (!mz_task_enabled() || !pid || _prepared.pid != pid ||
      NSProcessInfo.processInfo.systemUptime - _prepared.created > 5) return nil;
  id focus = mz_jev_captured_focus(pid);
  if (!focus || ![focus isEqual:_prepared.frame[@"focus_handle"]] ||
      NSPasteboard.generalPasteboard.changeCount != _preparedChange) return nil;
  return _prepared;
}

- (void)predict:(NSArray<MZHistoryEntry *> *)rows images:(NSDictionary *)images
         target:(pid_t)pid query:(NSString *)query completion:(void (^)(MZIntentPlan *))completion {
  [self expire];
  NSUInteger version = ++_predictionVersion;
  dispatch_async(_ax, ^{
    if (!mz_task_enabled()) return;
    NSDictionary *read = mz_task_ax_frame(pid, YES, nil);
    MZShape target = mz_expected(read);
    NSString *text = read ? mz_ocr_await_frame(pid, target && target != MZPicture ? 0 : 0.3, NULL) : nil;
    VNFeaturePrintObservation *print = read ? mz_ocr_print_for_pid(pid) : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self->_predictionVersion != version || !mz_task_enabled()) return;
      NSDictionary *context = [self augment:read pid:pid];
      if (!context) {
        MZIntentPlan *blocked = [MZIntentPlan new];
        blocked.blocked = YES;
        completion(blocked);
        return;
      }
      BOOL samePage = [self->_current[@"pid"] intValue] == pid && [mz_page_name(context) isEqual:mz_page_name(self->_current)];
      int64_t returned = samePage ? [self->_current[@"returned"] longLongValue] : 0;
      NSMutableDictionary *frame = [mz_return_context(context, self->_visits, returned ?: time(NULL)) mutableCopy];
      if (query.length && !mz_jev_looks_like_secret(query)) frame[@"query"] = query;
      if (text.length && !mz_jev_looks_like_secret(text)) frame[@"screen"] = text;
      if (print) frame[@"screen_print"] = print;
      [self rank:rows images:images frame:frame ready:^(MZIntentPlan *plan) {
        if (version == self->_predictionVersion) completion(plan);
      }];
    });
  });
}

- (int64_t)choice:(MZHistoryEntry *)row plan:(MZIntentPlan *)plan rank:(NSInteger)rank
        suggested:(int64_t)suggested manual:(BOOL)manual searched:(BOOL)searched {
  if (!mz_task_enabled() || !row.contentHash.length || !plan.frame || plan.blocked ||
      mz_jev_looks_like_secret(row.title)) return 0;
  MZTaskEvent choice = mz_scope(plan.frame, self.salt);
  if (!choice.app) return 0;
  choice.token = mz_token();
  choice.stamp = time(NULL);
  choice.item = row.rowID;
  choice.manual = manual || searched || (suggested && suggested != row.rowID);
  choice.rank = (int32_t)rank;
  choice.rejected = suggested != row.rowID ? suggested : 0;
  const MZTaskEvent *log = _events.bytes;
  for (NSUInteger i = 0; i < _events.length / sizeof(*log); i++) {
    MZTaskEvent past = log[i];
    if (past.stage < MZ_TASK_POSTED || past.stage == MZ_TASK_COPY || past.app != choice.app ||
        choice.stamp - past.stamp > 180 || !mz_same_page(choice, past)) continue;
    if (past.item != row.rowID) {
      if (past.field && past.field == choice.field && choice.stamp - past.stamp <= 8) {
        choice.rejected = past.item;
      } else {
        choice.previous = past.item;
      }
    }
    break;
  }
  [self record:choice hash:row.contentHash];
  NSNumber *key = @(choice.token);
  _pending[key] = @{@"stamp": @(choice.stamp)};
  if (row.contentKind == MZ_APP_CONTENT_TEXT &&
      row.contentBytes == (int64_t)[row.title lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) {
    id field = mz_jev_captured_focus(plan.pid);
    NSString *value = row.title;
    dispatch_async(_receipts, ^{
      NSDictionary *receipt = mz_task_receipt(field, value);
      dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_pending[key] && receipt) self->_pending[key] = @{@"stamp": @(choice.stamp), @"receipt": receipt};
      });
    });
  }
  return choice.token;
}

- (void)advance:(int64_t)token stage:(int)stage {
  if (!token || !_pending[@(token)] || !mz_task_enabled()) return;
  if (mz_task_learns()) {
    dispatch_async(mz_db_queue(), ^{ mz_task_advance(token, stage); });
    [self reloadEvents];
  } else {
    NSMutableData *updated = [_events mutableCopy];
    MZTaskEvent *items = updated.mutableBytes;
    for (NSUInteger i = 0; i < updated.length / sizeof(*items); i++) {
      if (items[i].token == token && items[i].stage == stage - 1) items[i].stage = stage;
    }
    _events = updated;
  }
  if (stage == MZ_TASK_POSTED) {
    NSDictionary *receipt = _pending[@(token)][@"receipt"];
    if (!receipt) { [_pending removeObjectForKey:@(token)]; return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_MSEC), _receipts, ^{
      BOOL observed = mz_task_observed(receipt);
      dispatch_async(dispatch_get_main_queue(), ^{
        if (observed) [self advance:token stage:MZ_TASK_OBSERVED];
        [self->_pending removeObjectForKey:@(token)];
      });
    });
  }
}
@end


static MZHistoryEntry *mz_fixture_entry(int64_t key, NSString *text, NSInteger kind, int64_t stamp) {
  MZHistoryEntry *row = [MZHistoryEntry new];
  row.rowID = key;
  row.contentHash = [@(key) stringValue];
  row.title = text;
  row.contentKind = kind;
  row.copiedAt = stamp;
  row.copyCount = 1;
  return row;
}

int mz_task_self_check(void) {
  @autoreleasepool {
    int failures = 0;
#define EXPECT_TASK(test, label) do { if (!(test)) { fprintf(stderr, "task-self-check FAIL: %s\n", label); failures++; } } while (0)
    EXPECT_TASK(mz_context_self_check() == 0, "reject non-schema integration data");
    const int64_t now = 100000;
    NSString *salt = @"fixture";
    NSDictionary *email = @{@"app_bundle_id": @"browser", @"window_document": @"https://test.example/orders",
                            @"focused_field_label": @"Email address", @"pid": @55};
    NSDictionary *name = @{@"app_bundle_id": @"browser", @"window_document": @"https://test.example/orders",
                           @"focused_field_label": @"Full name", @"pid": @55};
    MZTaskEvent target = mz_scope(email, salt);
    MZTaskEvent first = mz_scope(name, salt);
    EXPECT_TASK(target.site == first.site && target.page == first.page && target.field != first.field,
                "field keys distinguish fields on the same page");
    EXPECT_TASK(mz_scope(name, @"other local key").page != first.page, "location hashes are local");
    EXPECT_TASK(target.shape == MZEmail && first.shape == MZName, "infer field shape");
    EXPECT_TASK(mz_expected(@{@"text_before_caret": @"let a = env::var(\""}) == MZEnvironment, "editor syntax");
    EXPECT_TASK(mz_expected(@{@"column": @"Order ID"}) == MZOrder, "table header");
    EXPECT_TASK(mz_expected(@{@"field": @"Trace ID"}) == MZTrace, "browser label");
    EXPECT_TASK(mz_content_shape(@"DATABASE_URL", 1) == MZEnvironment, "environment key");
    EXPECT_TASK(mz_content_shape(@"Meeting notes", 1) == MZUnknown, "two words are not a shell command");
    EXPECT_TASK(mz_content_shape(@"SELECT id FROM tasks", 1) == MZSQL, "database statement");
    EXPECT_TASK(mz_image_strings()[@"fieldPatterns"] != nil && [mz_image_strings()[@"fieldPatterns"] count] == MZTicket,
                "local role vocabulary is complete");

    NSMutableArray *history = [NSMutableArray array];
    NSMutableDictionary *features = [NSMutableDictionary dictionary];
    for (NSInteger i = 1; i <= 2000; i++) {
      NSString *text = [NSString stringWithFormat:@"unrelated entry %ld", (long)i];
      if (i == 2) text = @"password = fixturesecret";
      if (i == 800) text = @"user@example.org";
      if (i == 1800) text = @"DATABASE_URL";
      MZHistoryEntry *row = mz_fixture_entry(i, text, 1, now - i);
      [history addObject:row];
      mz_index_item(features, row, nil);
    }
    NSData *empty = [NSData data];
    NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    MZIntentPlan *longPlan = mz_rank(history, features, email, @{}, empty, salt, now);
    double ms = 1000 * (NSProcessInfo.processInfo.systemUptime - start);
    EXPECT_TASK(longPlan.pick == 800 && [longPlan.shortlist containsObject:@800], "recall outside the newest twelve");
    EXPECT_TASK(longPlan.shortlist.count == 12 && [longPlan.shortlist.firstObject isEqual:@1], "bounded and keeps default");
    EXPECT_TASK(![longPlan.shortlist containsObject:@2], "credentials excluded before ranking");
    EXPECT_TASK(mz_rank(history, features, nil, @{}, empty, salt, now).blocked, "a secure destination blocks suggestions");
    NSDictionary *editor = @{@"app_bundle_id":@"editor", @"text_before_caret":@"let key = env::var(\""};
    EXPECT_TASK(mz_rank(history, features, editor, @{}, empty, salt, now).pick == 1800, "retrieve old environment key");

    NSArray *people = @[mz_fixture_entry(1, @"unrelated@example.org", 1, now-1),
                        mz_fixture_entry(2, @"Avery", 1, now-2),
                        mz_fixture_entry(3, @"avery@example.org", 1, now-3)];
    [features removeAllObjects];
    for (MZHistoryEntry *entry in people) mz_index_item(features, entry, nil);
    NSDictionary *copies = @{@"1": @{@"record": @"B"}, @"2": @{@"record": @"A"}, @"3": @{@"record": @"A"}};
    MZIntentPlan *tie = mz_rank(people, features, email, copies, empty, salt, now);
    EXPECT_TASK(!tie.pick && tie.marks.count == 2, "ambiguous matches mark without moving");
    first.item = 2;
    first.stamp = now - 5;
    first.stage = MZ_TASK_POSTED;
    NSData *step = [NSData dataWithBytes:&first length:sizeof(first)];
    EXPECT_TASK(mz_rank(people, features, email, copies, step, salt, now).pick == 3, "stay on the same person across fields");
    MZTaskEvent learned[2] = {target, target};
    for (int i=0; i<2; i++) {
      learned[i].item = 3;
      learned[i].stamp = now - 3600;
      learned[i].rejected = 1;
      learned[i].manual = 1;
      learned[i].stage = MZ_TASK_WRITTEN;
    }
    NSData *written = [NSData dataWithBytes:learned length:sizeof(learned)];
    EXPECT_TASK(!mz_rank(people, features, email, copies, written, salt, now).pick, "write alone cannot train a habit");
    learned[0].stage = learned[1].stage = MZ_TASK_OBSERVED;
    NSData *observed = [NSData dataWithBytes:learned length:sizeof(learned)];
    EXPECT_TASK(mz_rank(people, features, email, copies, observed, salt, now).pick == 3, "deliberate correction changes ranking");
    NSDictionary *other = @{@"app_bundle_id":@"browser", @"window_document":@"https://other.example/orders",
                            @"focused_field_label":@"Email address"};
    EXPECT_TASK(!mz_rank(people, features, other, copies, observed, salt, now).pick, "separate site prevents field-level transfer");

    NSArray *numbers = @[mz_fixture_entry(1, @"492321", 1, now-5), mz_fixture_entry(2, @"509041", 1, now-8)];
    [features removeAllObjects];
    for (MZHistoryEntry *entry in numbers) mz_index_item(features, entry, nil);
    NSDictionary *labels = @{@"1":@{@"shape":@(MZUser)}, @"2":@{@"shape":@(MZOrder)}};
    NSDictionary *order = @{@"app_bundle_id":@"browser", @"column":@"Order ID"};
    EXPECT_TASK(mz_rank(numbers, features, order, labels, empty, salt, now).pick == 2, "copy labels disambiguate opaque values");

    NSDictionary *chat = @{@"app_bundle_id":@"chat", @"window_title":@"Issue A"};
    NSDictionary *away = @{@"app_bundle_id":@"chat", @"window_title":@"Issue A", @"left":@(now-45),
                           @"nearby":@"Send the screenshot for 4821"};
    NSDictionary *returned = mz_return_context(chat, @[away], now);
    EXPECT_TASK([returned[@"intent"] isEqual:away[@"nearby"]], "return restores the original request");
    EXPECT_TASK(!mz_return_context(chat, @[away], now + 660)[@"intent"], "expired intent is forgotten");
    EXPECT_TASK(!mz_return_context(other, @[away], now)[@"intent"], "no cross-window intent");
    NSDictionary *changed = @{@"app_bundle_id":@"chat", @"window_title":@"(4) Issue A"};
    EXPECT_TASK([mz_return_context(changed, @[away], now)[@"intent"] isEqual:away[@"nearby"]], "ignore unread counters");
    NSDictionary *anotherChat = @{@"app_bundle_id":@"chat", @"window_title":@"Issue B"};
    EXPECT_TASK(!mz_return_context(anotherChat, @[away], now)[@"intent"], "same app, different conversation");
    NSDictionary *projectA = @{@"app_bundle_id":@"dev.zed.Zed", @"project":@"orders", @"file":@"report.rs"};
    NSDictionary *projectB = @{@"app_bundle_id":@"io.appmakes.otty", @"project":@"orders", @"branch":@"fix"};
    EXPECT_TASK(mz_scope(projectA, salt).site == mz_scope(projectB, salt).site, "project travels across apps");
    NSArray *items = @[mz_fixture_entry(1, @"https://test.example/4821", 2, now-3),
                       mz_fixture_entry(2, @"capture 4822", 3, now-4),
                       mz_fixture_entry(3, @"capture 4821", 3, now-30)];
    [features removeAllObjects];
    for (MZHistoryEntry *entry in items) mz_index_item(features, entry, nil);
    EXPECT_TASK(mz_rank(items, features, returned, copies, empty, salt, now).pick == 3, "exact issue and requested format beat recency");
    EXPECT_TASK(mz_key(salt, @"") == 0, "missing scope never matches by accident");
    float exact[] = {0, 0.6f, 0.8f};
    float otherLanguage[] = {1, 0.6f, 0.8f};
    NSData *vector = [NSData dataWithBytes:exact length:sizeof(exact)];
    NSData *incompatible = [NSData dataWithBytes:otherLanguage length:sizeof(otherLanguage)];
    EXPECT_TASK(mz_semantic_score(vector, vector) > 2.9 && mz_semantic_score(vector, incompatible) == 0 &&
                mz_semantic_score(vector, empty) == 0, "only comparable embeddings can contribute");
    EXPECT_TASK(mz_rank(items, features, chat, @{}, empty, salt, now).pick == 0,
                "an unrelated empty chat never causes an automatic move");
    if (!failures) printf("task-self-check ok: 2000 entries, warm ranking %.2f ms, recalled #800 and #1800\n", ms);
#undef EXPECT_TASK
    return failures != 0;
  }
}

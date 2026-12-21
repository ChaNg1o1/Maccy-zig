#import "macos_images.h"
#import "macos_jev.h"
#import "macos_app.h"
#import "macos_ocr.h"
#import <ImageIO/ImageIO.h>
#import <Vision/Vision.h>
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>

extern const char *mz_image_strings_json(void);

NSDictionary *mz_image_strings(void) {
  static NSDictionary *strings;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const char *bytes = mz_image_strings_json();
    strings = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:strlen(bytes)]
                                            options:0 error:NULL];
  });
  return strings;
}

CGImageRef mz_image_thumbnail(NSData *data, NSUInteger max_edge) {
  if (data.length == 0) return NULL;
  CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
  if (source == NULL) return NULL;
  NSDictionary *options = @{
    (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
    (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
    (__bridge id)kCGImageSourceShouldCacheImmediately: @YES,
    (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @(max_edge),
  };
  CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
  CFRelease(source);
  return thumb;
}

// A fresh opaque bitmap strips metadata and invisible RGB. Pad narrow images
// instead of stretching the text, since Jev rejects either side below 280px.
NSData *mz_image_jpeg(CGImageRef image, NSUInteger max_edge) {
  if (!image) return nil;
  size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
  if (!w || !h) return nil;
  double scale = MIN(1.0, MIN(max_edge, 1568) / (double)MAX(w, h));
  size_t width = MAX(280, lround(w * scale)), height = MAX(280, lround(h * scale));
  CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(NULL, width, height, 8, 0, rgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
  CGColorSpaceRelease(rgb);
  if (!ctx) return nil;
  CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
  CGContextFillRect(ctx, CGRectMake(0, 0, width, height));
  CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
  CGContextDrawImage(ctx, CGRectMake((width - w * scale) / 2, (height - h * scale) / 2, w * scale, h * scale), image);
  CGImageRef scaled = CGBitmapContextCreateImage(ctx);
  CGContextRelease(ctx);
  if (!scaled) return nil;
  NSMutableData *bytes = [NSMutableData data];
  CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)bytes, CFSTR("public.jpeg"), 1, NULL);
  BOOL ok = NO;
  if (dest) {
    NSDictionary *opts = @{(__bridge id)kCGImageDestinationLossyCompressionQuality: @0.82};
    CGImageDestinationAddImage(dest, scaled, (__bridge CFDictionaryRef)opts);
    ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
  }
  CGImageRelease(scaled);
  return ok && bytes.length <= 1024 * 1024 ? bytes : nil;
}

static NSImage *mz_image_colors(CGImageRef image, NSMutableArray<NSString *> *tags) {
  const size_t edge = 48;
  CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
  CGContextRef ctx = CGBitmapContextCreate(NULL, edge, edge, 8, edge * 4, rgb,
                                           kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(rgb);
  if (!ctx) return nil;
  CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image);
  CGFloat scale = edge / MAX(w, h);
  CGContextClearRect(ctx, CGRectMake(0, 0, edge, edge));
  CGContextDrawImage(ctx, CGRectMake((edge - w * scale) / 2, (edge - h * scale) / 2, w * scale, h * scale), image);
  const uint8_t *pixels = CGBitmapContextGetData(ctx);
  NSCountedSet *colors = [NSCountedSet set];
  NSUInteger count = 0;
  for (NSUInteger i = 0; i < edge * edge * 4; i += 4) {
    if (pixels[i + 3] < 128) continue;
    count++;
    int r = pixels[i], g = pixels[i + 1], b = pixels[i + 2];
    int high = MAX(MAX(r, g), b), low = MIN(MIN(r, g), b);
    NSString *color;
    if (high < 75) color = @"black";
    else if (high - low < 35) color = low > 208 ? @"white" : @"gray";
    else if (r > b && g > b && MIN(r, g) * 4 > high * 3) color = @"yellow";
    else if (r == high && g > r * 0.4 && g > b * 1.5) color = @"orange";
    else if (r > g && b > g && MIN(r, b) * 2 > high) color = @"purple";
    else color = r == high ? @"red" : g == high ? @"green" : @"blue";
    [colors addObject:color];
  }
  for (NSString *color in colors) {
    if ([colors countForObject:color] * 32 >= count) [tags addObject:color];
  }
  // Reuse the palette bitmap for results without retaining the full image.
  CGImageRef small = CGBitmapContextCreateImage(ctx);
  CGContextRelease(ctx);
  if (!small) return nil;
  NSImage *icon = [[NSImage alloc] initWithCGImage:small size:NSMakeSize(edge, edge)];
  CGImageRelease(small);
  return icon;
}

@implementation MZImageInfo
+ (instancetype)analyze:(NSData *)data {
  MZImageInfo *info = [self new];
  CGImageRef image = mz_image_thumbnail(data, 1568);
  if (!image) {
    info->_scanFailed = YES;
    return info;
  }
  VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
  VNRecognizeTextRequest *ocr = [VNRecognizeTextRequest new];
  ocr.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
  ocr.recognitionLanguages = mz_ocr_languages();
  VNDetectBarcodesRequest *codes = [VNDetectBarcodesRequest new];
  NSMutableArray<NSString *> *tags = [NSMutableArray array];
  NSMutableString *text = [NSMutableString string];
  // A text engine failure must not suppress local barcode matches. Only
  // a successful scan by both detectors can authorize a thumbnail.
  BOOL barcodeOK = [handler performRequests:@[codes] error:NULL];
  if (barcodeOK) {
    for (VNBarcodeObservation *code in codes.results) {
      [tags addObject:[code.symbology isEqualToString:VNBarcodeSymbologyQR] ? @"qr" : @"barcode"];
    }
  }
  NSError *error = nil;
  BOOL textOK = [handler performRequests:@[ocr] error:&error];
  info->_scanFailed = !textOK || !barcodeOK;
  info->_canShare = !info->_scanFailed && codes.results.count == 0;
  if (info->_scanFailed) {
    mz_jev_log(@"image withheld: barcode scan=%d, OCR=%d (%@ %ld)", barcodeOK, textOK, error.domain, (long)error.code);
  }
  if (textOK) {
    for (VNRecognizedTextObservation *line in ocr.results) {
      NSString *value = [line topCandidates:1].firstObject.string;
      if (mz_jev_looks_like_secret(value)) {
        info->_canShare = NO;
      } else if (value.length && text.length < 4096) {
        [text appendFormat:@"%@\n", value];
      }
    }
    if (ocr.results.count >= 3) [tags addObject:@"screenshot"];
  }
  info->_firstLine = [text componentsSeparatedByString:@"\n"].firstObject;
  info->_text = text.lowercaseString;
  if ([info->_text rangeOfString:@"error|failed|exception|fatal|panic|traceback"
                         options:NSRegularExpressionSearch].location != NSNotFound) {
    [tags addObject:@"error"];
  }
  VNClassifyImageRequest *classify = [VNClassifyImageRequest new];
  if ([handler performRequests:@[classify] error:NULL]) {
    for (VNClassificationObservation *label in classify.results) {
      if (label.confidence >= 0.35) [tags addObject:label.identifier.lowercaseString];
    }
  }
  if (mz_task_enabled() && info.canShare) {
    VNGenerateImageFeaturePrintRequest *print = [VNGenerateImageFeaturePrintRequest new];
    if ([handler performRequests:@[print] error:NULL]) info->_featurePrint = print.results.firstObject;
  }
  info->_preview = mz_image_colors(image, tags);
  CGImageRelease(image);
  info->_tags = [tags componentsJoinedByString:@" "];
  return info;
}
@end

@implementation MZImageQuery {
  NSString *_text;
  NSSet<NSString *> *_words;
  NSTimeInterval _start, _end;
}

- (instancetype)initWithText:(NSString *)text now:(NSDate *)now {
  self = [super init];
  if (!self) return nil;
  _text = [text.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSMutableSet *words = [NSMutableSet set];
  [_text enumerateSubstringsInRange:NSMakeRange(0, _text.length) options:NSStringEnumerationByWords
                         usingBlock:^(NSString *word, NSRange range, NSRange total, BOOL *stop) {
    if (word.length >= 2 && ![@[@"the", @"of", @"with", @"from", @"image", @"that"] containsObject:word]) {
      [words addObject:word];
    }
  }];
  NSDictionary *terms = mz_image_strings()[@"terms"];
  for (NSString *key in terms) {
    for (NSString *alias in terms[key]) {
      if ([_text containsString:alias]) [words addObject:key];
    }
  }
  NSCalendar *calendar = NSCalendar.currentCalendar;
  BOOL week = [words containsObject:@"lastweek"] || [words containsObject:@"thisweek"];
  if (week || [words containsObject:@"yesterday"] || [words containsObject:@"today"]) {
    NSCalendarUnit unit = week ? NSCalendarUnitWeekOfYear : NSCalendarUnitDay;
    BOOL past = [words containsObject:week ? @"lastweek" : @"yesterday"];
    NSDate *date = past ? [calendar dateByAddingUnit:unit value:-1 toDate:now options:0] : now;
    NSDate *start = nil;
    NSTimeInterval interval = 0;
    if ([calendar rangeOfUnit:unit startDate:&start interval:&interval forDate:date]) {
      _start = start.timeIntervalSince1970;
      _end = _start + interval;
    }
  } else if ([words containsObject:@"recent"]) {
    _end = now.timeIntervalSince1970 + 1;
    _start = _end - 15 * 60;
  }
  _barcodeSearch = [words containsObject:@"qr"] || [words containsObject:@"barcode"];
  _words = [words copy];
  return self;
}

- (BOOL)includesDate:(int64_t)copiedAt {
  return !_end || (copiedAt >= _start && copiedAt < _end);
}

- (NSInteger)score:(MZImageInfo *)info source:(NSString *)source {
  if (!_text.length) return 0;
  if (_barcodeSearch) return [info.tags containsString:@"qr"] || [info.tags containsString:@"barcode"] ? 100 : 0;
  // Vision and the query are already case-folded. Literal UTF-8 matching
  // avoids locale collation over thousands of OCR paragraphs on every key.
  const char *ocr = info.text.UTF8String ?: "";
  if (strstr(ocr, _text.UTF8String)) return 100;
  source = source.lowercaseString;
  if ([source containsString:_text]) return 80;
  NSInteger score = _end ? 1 : 0;
  for (NSString *word in _words) {
    if (strstr(ocr, word.UTF8String) || [source containsString:word]) score += 5;
    if ([info.tags containsString:word]) score += 3;
  }
  return score;
}
@end

NSData *mz_image_test_fixture(NSString *label, BOOL red) {
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
      initWithBitmapDataPlanes:NULL pixelsWide:1024 pixelsHigh:200 bitsPerSample:8
               samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
  [NSColor.whiteColor setFill];
  NSRectFill(NSMakeRect(0, 0, 1024, 200));
  [(red ? NSColor.redColor : NSColor.blueColor) setFill];
  NSRectFill(NSMakeRect(0, 0, 96, 200));
  if (!label) {
    CIFilter *code = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [code setValue:[@"fixture-qr" dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
    CIImage *image = code.outputImage;
    NSBitmapImageRep *barcode = [[NSBitmapImageRep alloc] initWithCIImage:image];
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationNone;
    [barcode drawInRect:NSMakeRect(110, 12, 176, 176)];
    label = @"Ticket";
  }
  [label drawAtPoint:NSMakePoint(306, 84)
      withAttributes:@{NSFontAttributeName: [NSFont monospacedSystemFontOfSize:38 weight:NSFontWeightMedium],
                       NSForegroundColorAttributeName: NSColor.blackColor}];
  [NSGraphicsContext restoreGraphicsState];
  return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

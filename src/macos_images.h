#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NSDictionary *mz_image_strings(void);
CGImageRef mz_image_thumbnail(NSData *data, NSUInteger max_edge) CF_RETURNS_RETAINED;
NSData *mz_image_jpeg(CGImageRef image, NSUInteger max_edge);

/// The serial database queue owns the read. Decode and Vision run on a worker.
NSData *mz_app_image_data(int64_t row_id, NSString *hash);

@class NSImage, VNFeaturePrintObservation;

/// Derived data lives only as long as the corresponding history item.
@interface MZImageInfo : NSObject
@property(nonatomic, strong, readonly) NSImage *preview;
@property(nonatomic, strong, readonly) VNFeaturePrintObservation *featurePrint;
@property(nonatomic, copy, readonly) NSString *text;
@property(nonatomic, copy, readonly) NSString *firstLine;
@property(nonatomic, copy, readonly) NSString *tags;
@property(nonatomic, readonly) BOOL canShare;
@property(nonatomic, readonly) BOOL scanFailed;
+ (instancetype)analyze:(NSData *)data;
@end

@interface MZImageQuery : NSObject
@property(nonatomic, readonly) BOOL barcodeSearch;
- (instancetype)initWithText:(NSString *)text now:(NSDate *)now;
- (BOOL)includesDate:(int64_t)copiedAt;
- (NSInteger)score:(MZImageInfo *)info source:(NSString *)source;
@end

NSData *mz_image_test_fixture(NSString *label, BOOL red);

#pragma once
#import "macos_app.h"
#import <AppKit/AppKit.h>

@class MZImageInfo;
dispatch_queue_t mz_db_queue(void);

@interface MZHistoryEntry : NSObject
@property(nonatomic) int64_t rowID;
@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy) NSString *app;
@property(nonatomic, copy) NSString *sourceContext;
@property(nonatomic, copy) NSString *contentHash;
@property(nonatomic) int64_t contentBytes;
@property(nonatomic) int64_t copiedAt;
@property(nonatomic) NSInteger contentKind;
@property(nonatomic) NSInteger copyCount;
@property(nonatomic) BOOL pinned;
@end

@interface MZIntentPlan : NSObject
@property(nonatomic, copy) NSArray<NSNumber *> *shortlist;
@property(nonatomic, copy) NSArray<NSNumber *> *marks;
@property(nonatomic, copy) NSDictionary<NSNumber *, NSString *> *reasons;
@property(nonatomic, copy) NSDictionary<NSNumber *, NSString *> *hashes;
@property(nonatomic, copy) NSDictionary *frame;
@property(nonatomic) int64_t pick;
@property(nonatomic) pid_t pid;
@property(nonatomic) NSTimeInterval created;
@property(nonatomic) BOOL blocked;
@end

// Memory is owned by the main thread. AX, embeddings and SQLite use separate
// queues. Text from these frames never enters the remote request builder.
@interface MZIntent : NSObject
+ (instancetype)shared;
- (void)activate:(NSRunningApplication *)app;
- (void)pause;
- (void)reset;
- (void)setHistory:(NSArray<MZHistoryEntry *> *)rows images:(NSDictionary<NSString *, MZImageInfo *> *)images;
- (void)noteCopy:(NSString *)hash title:(NSString *)title kind:(NSInteger)kind context:(NSDictionary *)context;
- (MZIntentPlan *)preparedFor:(pid_t)pid;
- (void)rank:(NSArray<MZHistoryEntry *> *)rows images:(NSDictionary *)images frame:(NSDictionary *)frame
       ready:(void (^)(MZIntentPlan *))ready;
- (void)predict:(NSArray<MZHistoryEntry *> *)rows images:(NSDictionary<NSString *, MZImageInfo *> *)images
         target:(pid_t)pid query:(NSString *)query completion:(void (^)(MZIntentPlan *))completion;
- (int64_t)choice:(MZHistoryEntry *)row plan:(MZIntentPlan *)plan rank:(NSInteger)rank
        suggested:(int64_t)suggested manual:(BOOL)manual searched:(BOOL)searched;
- (void)advance:(int64_t)token stage:(int)stage;
- (void)forget:(void (^)(BOOL))completion;
- (BOOL)receivedHint:(NSDictionary *)hint;
@end

NSArray<NSNumber *> *mz_task_settings(void);
BOOL mz_task_learns(void);
BOOL mz_task_bridge_enabled(void);
BOOL mz_task_shares_ranking(void);
BOOL mz_task_copy_labels(void);
void mz_task_configure(BOOL enabled, BOOL learn, BOOL bridge, BOOL share, BOOL labels);
NSDictionary *mz_task_ax_frame(pid_t pid, BOOL panel, NSString *copied);
NSDictionary *mz_task_copy_context(NSRunningApplication *front, NSString *marker, NSInteger change);
NSDictionary *mz_task_receipt(id field, NSString *expected);
BOOL mz_task_observed(NSDictionary *receipt);
void mz_task_change_owner(NSRunningApplication *previous, NSRunningApplication *current);
void mz_task_listen(BOOL enabled);
int mz_task_bridge_main(const char *mode);
int mz_task_self_check(void);
int mz_context_self_check(void);

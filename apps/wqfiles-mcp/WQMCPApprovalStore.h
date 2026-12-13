#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSUInteger const WQMCPMaximumPendingRequests;
FOUNDATION_EXPORT NSUInteger const WQMCPMaximumStoredRequests;

@interface WQMCPApprovalStore : NSObject
+ (instancetype)sharedStore;
- (instancetype)initWithDirectory:(NSString *)directory;
- (instancetype)initWithDirectory:(NSString *)directory clock:(NSTimeInterval (^)(void))clock;
- (NSDictionary<NSString *, id> *_Nullable)stageOperation:(NSString *)operation
                                               arguments:(NSDictionary<NSString *, id> *)arguments
                                                manifest:(NSArray<NSDictionary<NSString *, id> *> *)manifest
                                                 summary:(NSDictionary<NSString *, id> *)summary
                                                   error:(NSString *_Nullable *_Nullable)errorText;
- (NSArray<NSDictionary<NSString *, id> *> *)pendingRequests;
- (NSDictionary<NSString *, id> *_Nullable)requestWithID:(NSString *)requestID;
- (NSArray<NSDictionary<NSString *, id> *> *)manifestForRequest:(NSString *)requestID
                                                          offset:(NSUInteger)offset
                                                           limit:(NSUInteger)limit;
- (BOOL)approveRequest:(NSString *)requestID error:(NSString *_Nullable *_Nullable)errorText;
- (BOOL)rejectRequest:(NSString *)requestID;
- (BOOL)cancelRequest:(NSString *)requestID error:(NSString *_Nullable *_Nullable)errorText;
- (NSDictionary<NSString *, id> *_Nullable)claimApprovedRequest:(NSString *)requestID;
- (void)finishRequest:(NSString *)requestID result:(NSDictionary<NSString *, id> *)result success:(BOOL)success;
@end

NS_ASSUME_NONNULL_END

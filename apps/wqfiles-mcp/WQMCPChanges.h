#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class WQMCPApprovalStore;

NSDictionary<NSString *, id> *_Nullable WQMCPStageChange(NSDictionary<NSString *, id> *arguments, NSString *_Nullable *_Nullable errorText);
NSDictionary<NSString *, id> *_Nullable WQMCPExecuteApprovedRequest(NSDictionary<NSString *, id> *request, NSString *_Nullable *_Nullable errorText);

#ifdef WQ_MCP_CHANGES_TESTING
void WQMCPChangesSetStoreForTesting(WQMCPApprovalStore *store);
#endif

NS_ASSUME_NONNULL_END

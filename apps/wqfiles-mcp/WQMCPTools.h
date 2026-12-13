#import <Foundation/Foundation.h>
#import "WQMCPApprovalStore.h"
#import "WQMCPServer.h"

NS_ASSUME_NONNULL_BEGIN

NSArray<NSDictionary<NSString *, id> *> *WQMCPToolDefinitions(void);
NSDictionary<NSString *, id> *WQMCPHandleTool(NSString *name, NSDictionary<NSString *, id> *arguments, NSError **error);
BOOL WQMCPReadAccessEnabled(void);
BOOL WQMCPWriteAccessEnabled(void);
void WQMCPSetReadAccessEnabled(BOOL enabled);
void WQMCPSetWriteAccessEnabled(BOOL enabled);
void WQMCPConfigureServer(void);

NS_ASSUME_NONNULL_END

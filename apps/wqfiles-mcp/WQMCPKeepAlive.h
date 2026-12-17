#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const WQMCPKeepAlivePreference;
BOOL WQMCPKeepAliveEnabled(void);
void WQMCPKeepAliveSetEnabled(BOOL enabled);
void WQMCPKeepAliveResumeIfEnabled(void);

NS_ASSUME_NONNULL_END

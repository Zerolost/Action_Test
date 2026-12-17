#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

UIViewController *WQMCPSettingsController(void);
void WQMCPConfigureNotifications(void);
void WQMCPRestoreAtLaunch(void);
void WQMCPNotifyPendingApproval(NSString *requestID);
void WQMCPOpenApprovals(NSString *_Nullable requestID);

NS_ASSUME_NONNULL_END

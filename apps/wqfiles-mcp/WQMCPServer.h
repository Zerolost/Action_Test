#import <Foundation/Foundation.h>
#import "WQMCPProtocol.h"

NS_ASSUME_NONNULL_BEGIN

@class WQMCPServer;
WQMCPServer *WQMCPSharedServer(void);

@interface WQMCPServer : NSObject
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, readonly) NSString *token;
@property (nonatomic, readonly, nullable) NSString *loopbackURL;
@property (nonatomic, readonly, nullable) NSString *lanURL;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *tools;
@property (nonatomic, copy, nullable) WQMCPToolHandler toolHandler;
- (BOOL)startAllowingLAN:(BOOL)allowLAN error:(NSString *_Nullable *_Nullable)errorText;
- (void)stop;
- (NSString *)rotateToken;
@end

NS_ASSUME_NONNULL_END

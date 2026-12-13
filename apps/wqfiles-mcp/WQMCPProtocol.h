#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef NSDictionary * _Nullable (^WQMCPToolHandler)(NSString *name, NSDictionary<NSString *, id> *arguments, NSError **error);

@interface WQMCPHTTPRequestHeaders : NSObject
@property (nonatomic, readonly, copy) NSString *method;
@property (nonatomic, readonly, copy) NSString *target;
@property (nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, readonly) NSUInteger bodyOffset;
@property (nonatomic, readonly) unsigned long long bodyLength;
@end

WQMCPHTTPRequestHeaders * _Nullable WQMCPParseHTTPRequestHeaders(NSData *data, NSInteger *httpStatusCode);
BOOL WQMCPHTTPHostMatchesListener(NSString *host, NSString *listenerAddress, uint16_t port, BOOL *loopback);
BOOL WQMCPHTTPOriginMatchesHost(NSString *origin, NSString *host, BOOL loopback, uint16_t port);
BOOL WQMCPHTTPAuthorizationMatchesToken(NSString *authorization, NSString *token);
NSInteger WQMCPHTTPRouteStatus(NSString *method, NSString *target);
BOOL WQMCPHTTPContentTypeIsJSON(NSString *contentType);
BOOL WQMCPHTTPAcceptsJSON(NSString *accept);
NSString *WQMCPCurrentProtocolVersion(void);
NSArray<NSString *> *WQMCPSupportedProtocolVersions(void);
NSDictionary<NSString *, id> *WQMCPHandleMessage(id message, NSArray<NSDictionary<NSString *, id> *> *tools,
                                                  WQMCPToolHandler handler, BOOL *notification);

NS_ASSUME_NONNULL_END

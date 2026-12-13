#import <Foundation/Foundation.h>
#import <stdio.h>
#import "../WQMCPProtocol.h"

static NSUInteger failures;

static void check(BOOL condition, NSString *name)
{
    if (!condition) {
        failures++;
        fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    }
}

static NSDictionary *handle(NSDictionary *request, NSArray *tools)
{
    BOOL notification = NO;
    return WQMCPHandleMessage(request, tools, ^NSDictionary *(NSString *name, NSDictionary *arguments, NSError **error) {
        (void)error;
        return @{@"content": @[@{@"type": @"text", @"text": name}],
                 @"structuredContent": arguments, @"isError": @NO};
    }, &notification);
}

int main(void)
{
    NSArray *tools = @[@{@"name": @"list_directory", @"inputSchema": @{@"type": @"object"}}];
    NSDictionary *initialized = handle(@{@"jsonrpc": @"2.0", @"id": @1, @"method": @"initialize",
        @"params": @{@"protocolVersion": @"2025-11-25", @"capabilities": @{},
                     @"clientInfo": @{@"name": @"test", @"version": @"1"}}}, tools);
    check([initialized[@"result"][@"protocolVersion"] isEqual:@"2025-11-25"], @"negotiates current Minis protocol");
    check([initialized[@"result"][@"capabilities"][@"tools"] isKindOfClass:NSDictionary.class], @"declares tools capability");
    NSDictionary *fallback = handle(@{@"jsonrpc": @"2.0", @"id": @2, @"method": @"initialize",
        @"params": @{@"protocolVersion": @"2025-06-18"}}, tools);
    check([fallback[@"result"][@"protocolVersion"] isEqual:@"2025-06-18"], @"negotiates older supported version");
    NSDictionary *unsupported = handle(@{@"jsonrpc": @"2.0", @"id": @3, @"method": @"initialize",
        @"params": @{@"protocolVersion": @"2099-01-01"}}, tools);
    check([unsupported[@"error"][@"message"] containsString:@"version"], @"unsupported version identifies negotiation failure");
    NSDictionary *listed = handle(@{@"jsonrpc": @"2.0", @"id": @4, @"method": @"tools/list"}, tools);
    check([listed[@"result"][@"tools"] isEqual:tools], @"returns advertised tools");
    NSDictionary *called = handle(@{@"jsonrpc": @"2.0", @"id": @5, @"method": @"tools/call",
        @"params": @{@"name": @"list_directory", @"arguments": @{@"path": @"/tmp"}}}, tools);
    check([called[@"result"][@"structuredContent"][@"path"] isEqual:@"/tmp"], @"dispatches a valid tool call");
    NSDictionary *unknown = handle(@{@"jsonrpc": @"2.0", @"id": @6, @"method": @"tools/call",
        @"params": @{@"name": @"delete_everything", @"arguments": @{}}}, tools);
    check([unknown[@"error"][@"code"] integerValue] == -32602, @"rejects unadvertised tools");
    NSDictionary *bad = handle(@{@"jsonrpc": @"1.0", @"id": @7, @"method": @"ping"}, tools);
    check([bad[@"error"][@"code"] integerValue] == -32600, @"rejects invalid JSON-RPC version");
    BOOL notification = NO;
    WQMCPToolHandler notificationHandler = ^NSDictionary *(NSString *name, NSDictionary *arguments, NSError **error) {
        (void)name;
        (void)arguments;
        (void)error;
        return nil;
    };
    NSDictionary *notificationResponse = WQMCPHandleMessage(@{@"jsonrpc": @"2.0", @"method": @"notifications/initialized"}, tools, notificationHandler, &notification);
    check(notification && notificationResponse == nil, @"acknowledges initialized notification without JSON body");
    NSDictionary *badID = handle(@{@"jsonrpc": @"2.0", @"id": @YES, @"method": @"ping"}, tools);
    check([badID[@"error"][@"code"] integerValue] == -32600, @"rejects boolean request identifiers");
    if (failures) return 1;
    puts("WQMCPProtocolTests passed");
    return 0;
}

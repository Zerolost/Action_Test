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

static NSData *requestData(NSString *request)
{
    return [request dataUsingEncoding:NSASCIIStringEncoding];
}

static WQMCPHTTPRequestHeaders *parse(NSString *request, NSInteger *status)
{
    return WQMCPParseHTTPRequestHeaders(requestData(request), status);
}

static NSString *postPrefix(NSString *headers)
{
    return [NSString stringWithFormat:@"POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:18765\r\nAuthorization: Bearer test-token\r\nContent-Type: application/json\r\nAccept: application/json\r\n%@", headers];
}

int main(void)
{
    NSString *body = @"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}";
    NSString *valid = [NSString stringWithFormat:@"%@Content-Length: %lu\r\n\r\n%@", postPrefix(@""), (unsigned long)[body lengthOfBytesUsingEncoding:NSUTF8StringEncoding], body];
    NSInteger status = -1;
    WQMCPHTTPRequestHeaders *parsed = parse(valid, &status);
    check(parsed != nil && status == 0, @"parses a bounded HTTP/1.1 POST frame");
    check([parsed.method isEqualToString:@"POST"] && [parsed.target isEqualToString:@"/mcp"], @"retains method and exact request target");
    check(parsed.bodyLength == [body lengthOfBytesUsingEncoding:NSUTF8StringEncoding], @"parses decimal Content-Length exactly");
    check(parsed.bodyOffset + parsed.bodyLength == requestData(valid).length, @"body boundary excludes trailing bytes");

    check(parse([NSString stringWithFormat:@"%@Host: localhost:18765\r\nContent-Length: 0\r\n\r\n", postPrefix(@"")], &status) == nil && status == 400,
          @"rejects duplicate headers case-insensitively");
    check(parse([NSString stringWithFormat:@"%@Content-Length: 0\r\ncontent-length: 0\r\n\r\n", postPrefix(@"")], &status) == nil && status == 400,
          @"rejects duplicate Content-Length framing");
    check(parse([NSString stringWithFormat:@"%@Content-Length: 0\r\nTransfer-Encoding: chunked\r\n\r\n", postPrefix(@"")], &status) == nil && status == 400,
          @"rejects transfer encoding and CL smuggling");
    check(parse([NSString stringWithFormat:@"%@Content-Length: -1\r\n\r\n", postPrefix(@"")], &status) == nil && status == 400,
          @"rejects signed negative Content-Length");
    check(parse([NSString stringWithFormat:@"%@Content-Length: +1\r\n\r\n", postPrefix(@"")], &status) == nil && status == 400,
          @"rejects signed positive Content-Length");
    check(parse([NSString stringWithFormat:@"%@Content-Length: 18446744073709551616\r\n\r\n", postPrefix(@"")], &status) == nil && status == 413,
          @"rejects overflowing Content-Length");
    check(parse([NSString stringWithFormat:@"%@Content-Length: 2097153\r\n\r\n", postPrefix(@"")], &status) == nil && status == 413,
          @"rejects body above configured bound");
    check(parse([NSString stringWithFormat:@"%@Content-Length: 0\r\n folded: true\r\n\r\n", postPrefix(@"")], &status) == nil && status == 400,
          @"rejects obsolete folded headers");
    check(parse([NSString stringWithFormat:@"POST  /mcp HTTP/1.1\r\nHost: 127.0.0.1:18765\r\n\r\n"], &status) == nil && status == 400,
          @"rejects non-canonical request lines");
    NSString *largeValue = [@"x" stringByPaddingToLength:16400 withString:@"x" startingAtIndex:0];
    check(parse([NSString stringWithFormat:@"POST /mcp HTTP/1.1\r\nX-Large: %@\r\n\r\n", largeValue], &status) == nil && status == 431,
          @"rejects headers above the frame limit");
    check(parse([NSString stringWithFormat:@"%@Expect: 100-continue\r\nContent-Length: 0\r\n\r\n", postPrefix(@"")], &status) == nil && status == 417,
          @"rejects unsupported interim response expectations");

    BOOL loopback = NO;
    check(WQMCPHTTPHostMatchesListener(@"127.0.0.1:18765", @"127.0.0.1", 18765, &loopback) && loopback,
          @"accepts exact loopback authority");
    check(WQMCPHTTPHostMatchesListener(@"LOCALHOST:18765", @"127.0.0.1", 18765, &loopback) && loopback,
          @"accepts case-insensitive localhost on loopback only");
    check(!WQMCPHTTPHostMatchesListener(@"localhost:18765", @"192.168.1.4", 18765, &loopback),
          @"rejects localhost Host on LAN listener");
    check(!WQMCPHTTPHostMatchesListener(@"127.0.0.1:18766", @"127.0.0.1", 18765, &loopback),
          @"rejects Host on another port");
    check(WQMCPHTTPRouteStatus(@"GET", @"/mcp") == 405, @"rejects GET on the MCP route with 405");
    check(WQMCPHTTPRouteStatus(@"POST", @"/wrong") == 404, @"rejects other request targets");
    check(WQMCPHTTPRouteStatus(@"POST", @"/mcp") == 0, @"accepts only POST on the MCP route");
    check(WQMCPHTTPContentTypeIsJSON(@"application/json; charset=utf-8"), @"accepts parameterized JSON media type");
    check(!WQMCPHTTPContentTypeIsJSON(@"application/jsonp"), @"rejects JSON media type prefix lookalikes");
    check(WQMCPHTTPAcceptsJSON(@"application/json, text/event-stream"), @"accepts JSON in a media range list");
    check(WQMCPHTTPAcceptsJSON(@"*/*"), @"accepts wildcard response media range");
    check(!WQMCPHTTPAcceptsJSON(@"application/json;q=0, */*;q=1"), @"honors exact JSON quality over wildcard");
    check(!WQMCPHTTPAcceptsJSON(@"text/event-stream"), @"rejects clients that do not accept JSON");
    check(WQMCPHTTPOriginMatchesHost(@"http://127.0.0.1:18765", @"127.0.0.1:18765", YES, 18765),
          @"accepts same-origin loopback origin");
    check(!WQMCPHTTPOriginMatchesHost(@"https://127.0.0.1:18765", @"127.0.0.1:18765", YES, 18765),
          @"rejects TLS origin on cleartext endpoint");
    check(!WQMCPHTTPOriginMatchesHost(@"http://127.0.0.1:18765/", @"127.0.0.1:18765", YES, 18765),
          @"rejects origin paths");
    check(!WQMCPHTTPOriginMatchesHost(@"http://evil.example:18765", @"127.0.0.1:18765", YES, 18765),
          @"rejects cross-origin host");
    check(WQMCPHTTPAuthorizationMatchesToken(@"Bearer test-token", @"test-token"), @"accepts correct bearer token");
    check(WQMCPHTTPAuthorizationMatchesToken(@"bEaReR test-token", @"test-token"), @"parses case-insensitive bearer scheme");
    check(!WQMCPHTTPAuthorizationMatchesToken(@"Bearer test-tokenx", @"test-token"), @"rejects a wrong bearer token");
    check(!WQMCPHTTPAuthorizationMatchesToken(@"Bearer  test-token", @"test-token"), @"rejects extra bearer whitespace");
    check(!WQMCPHTTPAuthorizationMatchesToken(@"Basic test-token", @"test-token"), @"rejects non-bearer authorization");

    check([WQMCPCurrentProtocolVersion() isEqualToString:@"2025-11-25"], @"selects current Minis MCP version");
    check([WQMCPSupportedProtocolVersions() containsObject:@"2025-06-18"], @"retains required compatibility version");
    check([WQMCPSupportedProtocolVersions() containsObject:@"2025-03-26"], @"retains optional legacy protocol version");
    NSArray *tools = @[];
    BOOL notification = NO;
    WQMCPToolHandler noOpHandler = ^NSDictionary *(NSString *name, NSDictionary *arguments, NSError **error) {
        (void)name;
        (void)arguments;
        (void)error;
        return nil;
    };
    NSDictionary *invalidNotification = WQMCPHandleMessage(@{@"jsonrpc": @"1.0", @"method": @"notifications/initialized"}, tools, noOpHandler, &notification);
    check(invalidNotification != nil && !notification && [invalidNotification[@"error"][@"code"] integerValue] == -32600,
          @"returns JSON-RPC error for malformed id-less request");
    NSDictionary *validNotification = WQMCPHandleMessage(@{@"jsonrpc": @"2.0", @"method": @"notifications/initialized"}, tools, noOpHandler, &notification);
    check(validNotification == nil && notification, @"identifies only valid notifications without responses");

    if (failures) return 1;
    puts("WQMCPHTTPTransportTests passed");
    return 0;
}

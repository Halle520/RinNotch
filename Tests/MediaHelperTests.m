// clang -fobjc-arc -framework Foundation Tests/MediaHelperTests.m -o /tmp/helper-tests && /tmp/helper-tests
#import "../Helper/rinmedia.m"

static BOOL sends(int pid, NSString *cover) {
    NSMutableDictionary *event = [@{@"pid": @(pid), @"title": @"Same",
                                    @"artist": @"Artist", @"album": @"Album"} mutableCopy];
    attachArtwork(event, [cover dataUsingEncoding:NSUTF8StringEncoding]);
    return event[@"artwork"] != nil;
}

int main(void) {
    @autoreleasepool {
        assert(sends(1, @"A"));
        assert(!sends(1, @"A"));
        assert(!sends(2, nil));
        assert(sends(1, @"A"));
        assert(sends(2, @"A"));
        assert(sends(2, @"B"));
        assert(!sends(2, @"B"));
        assert(sends(1, @"A"));
    }
}

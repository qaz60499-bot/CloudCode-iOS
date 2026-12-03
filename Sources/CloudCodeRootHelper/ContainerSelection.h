#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>

// Shared by the real helper and the macOS regression harness. A stale directory is
// only a fallback candidate; filesystem enumeration order never establishes identity.
static NSDictionary<NSString *, NSString *> *CCUniqueDataContainers(NSString *root, BOOL (^valid)(NSString *))
{
    NSDirectoryEnumerator *entries = [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:root]
        includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsSubdirectoryDescendants errorHandler:nil];
    NSMutableDictionary *unique = [NSMutableDictionary dictionary];
    NSMutableSet *ambiguous = [NSMutableSet set];
    NSUInteger visited = 0;
    for (NSURL *url in entries) {
        if (++visited > 4096) { return @{}; } // A partial scan cannot prove uniqueness.
        NSString *path = url.path;
        if (!valid(path)) { continue; }
        NSDictionary *metadata = [NSDictionary dictionaryWithContentsOfFile:
            [path stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"]];
        NSString *identifier = metadata[@"MCMMetadataIdentifier"];
        if (![identifier isKindOfClass:NSString.class] || identifier.length == 0) { continue; }
        if (unique[identifier]) { [ambiguous addObject:identifier]; }
        else { unique[identifier] = path; }
    }
    [unique removeObjectsForKeys:ambiguous.allObjects];
    return unique.copy;
}

static NSString *CCCurrentDataContainer(NSString *bundleID,
                                       NSString *(^registered)(NSString *), BOOL (^valid)(NSString *),
                                       NSTimeInterval timeout)
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *registeredPath = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            @try { registeredPath = registered(bundleID); }
            @catch (__unused NSException *exception) { registeredPath = nil; }
            dispatch_semaphore_signal(done);
        }
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))) == 0) {
        if (registeredPath.length > 0) {
            // A registered but unusable path must not silently select an old UUID.
            return valid(registeredPath) ? registeredPath : nil;
        }
    }
    // Unavailable registration cannot establish which surviving UUID is current.
    return nil;
}

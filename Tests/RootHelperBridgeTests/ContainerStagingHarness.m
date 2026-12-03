#import <Foundation/Foundation.h>
#import "ContainerSelection.h"
#import "IPAStaging.h"
#import <sys/wait.h>

static void Require(BOOL condition, NSString *message)
{
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}

static void MakeContainer(NSString *path, NSString *bundleID)
{
    Require([NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil], @"create container");
    Require([@{@"MCMMetadataIdentifier": bundleID} writeToFile:
        [path stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"] atomically:YES], @"write container metadata");
}

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] stringByResolvingSymlinksInPath];
        NSString *old = [root stringByAppendingPathComponent:@"old"];
        NSString *current = [root stringByAppendingPathComponent:@"current"];
        MakeContainer(old, @"com.example.target");
        MakeContainer(current, @"com.example.target");
        BOOL (^valid)(NSString *) = ^BOOL(NSString *path) {
            int fd = CCOpenStagingDirectory(path);
            if (fd < 0) { return NO; }
            close(fd); return YES;
        };
        Require(CCUniqueDataContainers(root, valid)[@"com.example.target"] == nil, @"duplicate filesystem UUIDs must be omitted");
        Require([CCCurrentDataContainer(@"com.example.target", ^NSString *(NSString *identifier) { return current; }, valid, 0.2)
            isEqualToString:current], @"registered current UUID wins while old UUID still exists");
        [fm removeItemAtPath:current error:nil];
        Require([CCUniqueDataContainers(root, valid)[@"com.example.target"] isEqualToString:old], @"unique filesystem path remains discovery evidence");
        Require(CCCurrentDataContainer(@"com.example.target", ^NSString *(NSString *identifier) { return nil; }, valid, 0.2) == nil,
            @"unregistered app cannot revive the only surviving old UUID");
        Require(CCCurrentDataContainer(@"com.example.target", ^NSString *(NSString *identifier) { return current; }, valid, 0.2) == nil,
            @"invalid registered path must not fall back to old UUID");
        dispatch_semaphore_t release = dispatch_semaphore_create(0);
        Require(CCCurrentDataContainer(@"com.example.target", ^NSString *(NSString *identifier) {
            dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER); return old;
        }, valid, 0.01) == nil, @"timed-out registry must not authorize an old UUID");
        dispatch_semaphore_signal(release);

        NSString *operation = NSUUID.UUID.UUIDString;
        NSString *directoryPath = [root stringByAppendingPathComponent:operation];
        [fm createDirectoryAtPath:directoryPath withIntermediateDirectories:NO attributes:nil error:nil];
        NSString *archivePath = [directoryPath stringByAppendingPathComponent:@"approved.ipa"];
        [@"abc" writeToFile:archivePath atomically:NO encoding:NSUTF8StringEncoding error:nil];
        [@"" writeToFile:[directoryPath stringByAppendingPathComponent:@"lease"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
        int directory = CCOpenStagingDirectory(directoryPath);
        struct stat archiveInfo, directoryInfo;
        Require(directory >= 0 && stat(archivePath.fileSystemRepresentation, &archiveInfo) == 0 && fstat(directory, &directoryInfo) == 0, @"pin test operation");
        NSDictionary *record = @{@"version": @1, @"operationID": operation, @"ownerUID": @(getuid()),
            @"directoryIdentity": @{@"device": @((uint64_t)directoryInfo.st_dev), @"inode": @((uint64_t)directoryInfo.st_ino)}};
        [[NSJSONSerialization dataWithJSONObject:record options:0 error:nil] writeToFile:[directoryPath stringByAppendingPathComponent:@"transaction.json"] atomically:YES];
        Require(CCStagingRecordMatches(CCReadStagingRecord(directory), operation, directory), @"operation identity metadata round trip");
        NSString *digest = @"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
        int archive = CCOpenApprovedIPA(directory, digest, archiveInfo.st_dev, archiveInfo.st_ino, NO);
        Require(archive >= 0, @"actual helper consumer verifies expected hash and inode"); close(archive);
        Require(CCOpenApprovedIPA(directory, digest, archiveInfo.st_dev, archiveInfo.st_ino + 1, NO) < 0, @"consumer rejects replaced inode");
        [@"abd" writeToFile:archivePath atomically:NO encoding:NSUTF8StringEncoding error:nil];
        Require(CCOpenApprovedIPA(directory, digest, archiveInfo.st_dev, archiveInfo.st_ino, NO) < 0, @"consumer rejects changed bytes");
        [fm removeItemAtPath:archivePath error:nil];
        [fm createSymbolicLinkAtPath:archivePath withDestinationPath:[old stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"] error:nil];
        Require(CCOpenApprovedIPA(directory, digest, archiveInfo.st_dev, archiveInfo.st_ino, NO) < 0, @"consumer rejects symlink");
        int rootFD = CCOpenStagingDirectory(root);
        Require(!CCRemoveStagingOperation(rootFD, operation, directory), @"cleanup refuses symlink contents");
        [fm removeItemAtPath:archivePath error:nil];
        [@"abc" writeToFile:archivePath atomically:NO encoding:NSUTF8StringEncoding error:nil];

        int shared = CCOpenStagingLease(directory, LOCK_SH);
        Require(shared >= 0 && CCOpenStagingLease(directory, LOCK_EX) < 0, @"active host lease blocks recovery");
        int ready[2], finish[2];
        Require(pipe(ready) == 0 && pipe(finish) == 0, @"create orphan test pipes");
        pid_t child = fork();
        Require(child >= 0, @"fork lease holder");
        if (child == 0) {
            close(ready[0]); close(finish[1]);
            char byte = 'x'; write(ready[1], &byte, 1); read(finish[0], &byte, 1);
            _exit(0);
        }
        close(ready[1]); close(finish[0]); char byte;
        Require(read(ready[0], &byte, 1) == 1, @"child inherited lease");
        close(shared);
        Require(CCOpenStagingLease(directory, LOCK_EX) < 0, @"installer lease survives parent close");
        write(finish[1], "x", 1); waitpid(child, NULL, 0); close(ready[0]); close(finish[1]);
        int exclusive = CCOpenStagingLease(directory, LOCK_EX);
        Require(exclusive >= 0, @"terminated installer becomes reclaimable");
        Require(CCRemoveStagingOperation(rootFD, operation, directory), @"bounded cleanup removes only known operation contents");
        close(exclusive); close(directory); close(rootFD);
        Require([fm fileExistsAtPath:old], @"cleanup preserves unrelated directory");
        [fm removeItemAtPath:root error:nil];
        puts("PASS: registered containers, consumer hash/identity, inherited leases and bounded staging cleanup");
    }
    return 0;
}

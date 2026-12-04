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
        NSString *physicalOld = [old hasPrefix:@"/var/"] ? [@"/private" stringByAppendingString:old] : old;
        Require(valid(old) && valid(physicalOld), @"both platform /var spellings open the same valid container");
        Require(!valid([old stringByAppendingString:@"/../old"]) && !valid(@"relative/path"), @"noncanonical and relative directories remain rejected");
        NSString *alias = [root stringByAppendingPathComponent:@"alias"];
        Require([fm createSymbolicLinkAtPath:alias withDestinationPath:old error:nil], @"create untrusted directory symlink");
        Require(!valid(alias), @"arbitrary directory symlinks remain rejected");
        Require([fm removeItemAtPath:alias error:nil], @"remove symlink fixture");
        Require(CCUniqueDataContainers(root, valid)[@"com.example.target"] == nil, @"duplicate filesystem UUIDs must be omitted");
        Require([CCCurrentDataContainer(@"com.example.target", ^NSString *(NSString *identifier) { return current; }, valid, 0.2)
            isEqualToString:current], @"registered current UUID wins while old UUID still exists");
        NSError *removalError = nil;
        Require([fm removeItemAtPath:current error:&removalError], [NSString stringWithFormat:@"remove current fixture: %@", removalError]);
        NSDictionary<NSString *, NSString *> *unique = CCUniqueDataContainers(root, valid);
        NSString *discovered = unique[@"com.example.target"];
        // Foundation's enumerator can return the /private/var spelling of an
        // input /var URL. Discovery promises the unique directory's identity,
        // while CCCurrentDataContainer below still requires authoritative registration.
        int expectedFD = CCOpenStagingDirectory(old);
        int discoveredFD = discovered ? CCOpenStagingDirectory(discovered) : -1;
        struct stat expectedInfo = {0}, discoveredInfo = {0};
        BOOL expectedReadable = expectedFD >= 0 && fstat(expectedFD, &expectedInfo) == 0;
        BOOL discoveredReadable = discoveredFD >= 0 && fstat(discoveredFD, &discoveredInfo) == 0;
        BOOL uniqueIdentity = unique.count == 1 && expectedReadable && discoveredReadable &&
            expectedInfo.st_dev == discoveredInfo.st_dev && expectedInfo.st_ino == discoveredInfo.st_ino;
        if (uniqueIdentity && ![discovered isEqualToString:old]) {
            fprintf(stdout, "discovery path alias: expected=%s actual=%s identity=%llu:%llu\n",
                old.UTF8String, discovered.UTF8String,
                (unsigned long long)discoveredInfo.st_dev, (unsigned long long)discoveredInfo.st_ino);
        }
        if (!uniqueIdentity) {
            fprintf(stderr, "discovery root=%s expected=%s actual=%s count=%lu expectedIdentity=%llu:%llu actualIdentity=%llu:%llu\n",
                root.UTF8String, old.UTF8String, discovered.UTF8String ?: "<nil>", (unsigned long)unique.count,
                (unsigned long long)expectedInfo.st_dev, (unsigned long long)expectedInfo.st_ino,
                (unsigned long long)discoveredInfo.st_dev, (unsigned long long)discoveredInfo.st_ino);
            for (NSURL *candidate in [fm contentsOfDirectoryAtURL:[NSURL fileURLWithPath:root] includingPropertiesForKeys:nil options:0 error:nil]) {
                fprintf(stderr, "discovery candidate=%s standardized=%s valid=%d\n", candidate.path.UTF8String,
                    candidate.path.stringByStandardizingPath.UTF8String, valid(candidate.path));
            }
        }
        if (expectedFD >= 0) { close(expectedFD); }
        if (discoveredFD >= 0) { close(discoveredFD); }
        Require(uniqueIdentity, @"unique filesystem path remains discovery evidence");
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

        NSString *moved = [directoryPath stringByAppendingString:@"-moved"];
        Require([fm moveItemAtPath:directoryPath toPath:moved error:nil], @"rename pinned directory");
        Require([fm createDirectoryAtPath:directoryPath withIntermediateDirectories:NO attributes:nil error:nil], @"replace old pathname");
        Require([@"wrong" writeToFile:archivePath atomically:NO encoding:NSUTF8StringEncoding error:nil], @"write decoy archive");
        pid_t launcher = fork();
        Require(launcher >= 0, @"fork one-shot installer regression");
        if (launcher == 0) {
            // Only async-signal-safe C calls after fork; exercise the same spawn
            // function as the real helper without changing the test parent's cwd.
            char *args[] = {"/bin/sh", "-c", "test \"$(cat approved.ipa)\" = abc", NULL};
            char *env[] = {"PATH=/usr/bin:/bin", NULL};
            pid_t invalid = 0, installer = 0;
            if (CCSpawnInstallerFromPinnedDirectory(&invalid, -1, args[0], args, env) == 0 || invalid != 0) { _exit(1); }
            if (CCSpawnInstallerFromPinnedDirectory(&installer, directory, args[0], args, env) != 0) { _exit(2); }
            int status = 0;
            pid_t waited;
            do { waited = waitpid(installer, &status, 0); } while (waited < 0 && errno == EINTR);
            _exit(waited == installer && WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : 3);
        }
        int launchStatus = 0;
        Require(waitpid(launcher, &launchStatus, 0) == launcher && WIFEXITED(launchStatus) && WEXITSTATUS(launchStatus) == 0,
            @"spawn consumes pinned approved.ipa after rename and rejects invalid directory");
        Require([fm removeItemAtPath:directoryPath error:nil] && [fm moveItemAtPath:moved toPath:directoryPath error:nil], @"restore staging fixture");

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

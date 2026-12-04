#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <dirent.h>
#import <errno.h>
#import <string.h>
#import <spawn.h>

static int CCOpenStagingDirectory(NSString *path)
{
    // Foundation may spell /private/var as /var when standardizing. Accept that
    // platform alias before the lexical check; all other links still fail openat.
    if ([path hasPrefix:@"/private/var/"]) { path = [path substringFromIndex:8]; }
    if (![path hasPrefix:@"/"] || ![path isEqualToString:path.stringByStandardizingPath]) { return -1; }
    // iOS and macOS expose /var as a platform symlink; all subsequent components
    // are opened without following links, including the app's tmp and operation.
    if ([path hasPrefix:@"/var/"]) { path = [@"/private" stringByAppendingString:path]; }
    int fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    for (NSString *component in path.pathComponents) {
        if ([component isEqualToString:@"/"]) { continue; }
        int next = openat(fd, component.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        close(fd);
        if (next < 0) { return -1; }
        fd = next;
    }
    return fd;
}

// Only the dedicated one-shot install process may call this: its cwd remains
// pinned until exit. iOS does not provide posix_spawn_file_actions_addfchdir_np.
// fchdir preserves directory identity even if a mobile-owned ancestor is renamed.
static int CCSpawnInstallerFromPinnedDirectory(pid_t *child, int directory,
                                              const char *executable,
                                              char *const argv[], char *const envp[])
{
    *child = 0;
    if (fchdir(directory) != 0) { return errno; }
    return posix_spawn(child, executable, NULL, NULL, argv, envp);
}

static NSDictionary *CCReadStagingRecord(int directory)
{
    int fd = openat(directory, "transaction.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    struct stat info;
    if (fd < 0) { return nil; }
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size <= 0 || info.st_size > 4096) { close(fd); return nil; }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)info.st_size];
    ssize_t count = read(fd, data.mutableBytes, data.length);
    close(fd);
    if (count != (ssize_t)data.length) { return nil; }
    id result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [result isKindOfClass:NSDictionary.class] ? result : nil;
}

static BOOL CCStagingRecordMatches(NSDictionary *record, NSString *operation, int directory)
{
    struct stat info;
    NSDictionary *identity = record[@"directoryIdentity"];
    if (![record[@"ownerUID"] isKindOfClass:NSNumber.class] || ![identity isKindOfClass:NSDictionary.class] ||
        ![identity[@"device"] isKindOfClass:NSNumber.class] || ![identity[@"inode"] isKindOfClass:NSNumber.class]) { return NO; }
    return fstat(directory, &info) == 0 && S_ISDIR(info.st_mode) &&
        [record[@"version"] isEqual:@1] && [record[@"operationID"] isEqual:operation] &&
        [[NSUUID alloc] initWithUUIDString:operation] != nil &&
        [identity[@"device"] unsignedLongLongValue] == (uint64_t)info.st_dev &&
        [identity[@"inode"] unsignedLongLongValue] == (uint64_t)info.st_ino &&
        (info.st_uid == [record[@"ownerUID"] unsignedIntValue] || info.st_uid == 0);
}

static BOOL CCWriteStagingPhase(int directory, NSDictionary *record, NSString *phase)
{
    NSMutableDictionary *updated = record.mutableCopy;
    updated[@"phase"] = phase;
    NSData *data = [NSJSONSerialization dataWithJSONObject:updated options:0 error:nil];
    if (!data || data.length > 4096) { return NO; }
    int fd = openat(directory, "transaction.pending", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) { return NO; }
    BOOL written = write(fd, data.bytes, data.length) == (ssize_t)data.length && fsync(fd) == 0;
    close(fd);
    if (!written || renameat(directory, "transaction.pending", directory, "transaction.json") != 0) {
        unlinkat(directory, "transaction.pending", 0); return NO;
    }
    return fsync(directory) == 0 || errno == EINVAL;
}

static int CCOpenStagingLease(int directory, int mode)
{
    // Intentionally inherited by TrollStore: an interrupted parent may not reclaim
    // an archive while its installer child still consumes it.
    int fd = openat(directory, "lease", O_RDWR | O_NOFOLLOW);
    struct stat info;
    if (fd < 0) { return -1; }
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_nlink != 1 || flock(fd, mode | LOCK_NB) != 0) {
        int code = errno == 0 ? EINVAL : errno;
        close(fd); errno = code; return -1;
    }
    return fd;
}

static int CCOpenApprovedIPA(int directory, NSString *sha256, uint64_t device, uint64_t inode, BOOL takeOwnership)
{
    if (sha256.length != 64) { return -1; }
    int fd = openat(directory, "approved.ipa", O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    struct stat before, after;
    if (fd < 0) { return -1; }
    BOOL valid = fstat(fd, &before) == 0 && S_ISREG(before.st_mode) && before.st_nlink == 1 &&
        (uint64_t)before.st_dev == device && (uint64_t)before.st_ino == inode &&
        before.st_size > 0 && before.st_size <= 4LL * 1024 * 1024 * 1024;
    if (valid) { valid = flock(fd, LOCK_EX | LOCK_NB) == 0; }
    if (valid && takeOwnership) {
        valid = fchown(directory, 0, 0) == 0 && fchmod(directory, 0700) == 0 &&
                fchown(fd, 0, 0) == 0 && fchmod(fd, 0400) == 0;
    }
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t buffer[65536];
    uint64_t total = 0;
    while (valid) {
        ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count < 0 && errno == EINTR) { continue; }
        if (count < 0) { valid = NO; break; }
        if (count == 0) { break; }
        total += (uint64_t)count;
        if (total > 4ULL * 1024 * 1024 * 1024) { valid = NO; break; }
        CC_SHA256_Update(&context, buffer, (CC_LONG)count);
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    NSMutableString *actual = [NSMutableString string];
    for (NSUInteger index = 0; index < sizeof(digest); index++) { [actual appendFormat:@"%02x", digest[index]]; }
    valid = valid && [actual isEqualToString:sha256] && fstat(fd, &after) == 0 &&
        before.st_dev == after.st_dev && before.st_ino == after.st_ino && before.st_size == after.st_size && total == (uint64_t)after.st_size;
    if (!valid) { close(fd); return -1; }
    lseek(fd, 0, SEEK_SET);
    return fd;
}

static BOOL CCRemoveStagingOperation(int root, NSString *operation, int directory)
{
    struct stat pinned, current;
    if (fstat(directory, &pinned) != 0 || fstatat(root, operation.fileSystemRepresentation, &current, AT_SYMLINK_NOFOLLOW) != 0 ||
        pinned.st_dev != current.st_dev || pinned.st_ino != current.st_ino) { return NO; }
    DIR *entries = fdopendir(dup(directory));
    if (!entries) { return NO; }
    rewinddir(entries);
    BOOL valid = YES;
    struct dirent *entry;
    while ((entry = readdir(entries))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) { continue; }
        if (strcmp(entry->d_name, "approved.ipa") && strcmp(entry->d_name, "transaction.json") &&
            strcmp(entry->d_name, "transaction.pending") && strcmp(entry->d_name, "lease")) { valid = NO; break; }
        struct stat file;
        if (fstatat(directory, entry->d_name, &file, AT_SYMLINK_NOFOLLOW) != 0 || !S_ISREG(file.st_mode) || file.st_nlink != 1) { valid = NO; break; }
    }
    closedir(entries);
    if (!valid) { return NO; }
    for (const char **name = (const char *[]){"approved.ipa", "transaction.pending", "transaction.json", "lease", NULL}; *name; name++) {
        if (unlinkat(directory, *name, 0) != 0 && errno != ENOENT) { return NO; }
    }
    return unlinkat(root, operation.fileSystemRepresentation, AT_REMOVEDIR) == 0;
}

// PhotoKit bridge (Objective-C, compiled through cgo).
// Only data access: fetch video assets, write one resource to a file, create an
// asset from a file, delete assets, authorization status. No manifest / policy /
// date math lives here.

#import <Foundation/Foundation.h>
#import <Photos/Photos.h>
#import <CoreLocation/CoreLocation.h>
#import "photos.h"

void vv_free(const char *p) {
    if (p) free((void *)p);
}

static const char *toC(id obj) {
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:&err];
    if (!data) {
        NSString *fallback = [NSString stringWithFormat:@"{\"ok\":false,\"error\":\"json encode failed\"}"];
        return strdup(fallback.UTF8String);
    }
    NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return strdup(s.UTF8String ?: "{}");
}

static NSISO8601DateFormatter *isoPlain(void) {
    static NSISO8601DateFormatter *f = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [[NSISO8601DateFormatter alloc] init];
        f.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    });
    return f;
}

static NSString *isoString(NSDate *d) {
    return d ? [isoPlain() stringFromDate:d] : nil;
}

static NSDate *parseISO(NSString *s) {
    if (![s isKindOfClass:[NSString class]]) return nil;
    NSISO8601DateFormatter *frac = [[NSISO8601DateFormatter alloc] init];
    frac.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    NSDate *d = [frac dateFromString:s];
    if (!d) d = [isoPlain() dateFromString:s];
    return d;
}

static NSString *statusString(PHAuthorizationStatus s) {
    switch (s) {
        case PHAuthorizationStatusNotDetermined: return @"未询问(notDetermined)";
        case PHAuthorizationStatusDenied: return @"已拒绝(denied)";
        case PHAuthorizationStatusRestricted: return @"受系统限制(restricted)";
        case PHAuthorizationStatusLimited: return @"有限访问(limited)";
        case PHAuthorizationStatusAuthorized: return @"已授权(authorized)";
        default: return [NSString stringWithFormat:@"未知(%ld)", (long)s];
    }
}

static NSDictionary *errorDict(NSError *e, NSString *fallback) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"ok"] = @NO;
    d[@"error"] = e.localizedDescription ?: fallback;
    if ([e.domain isEqualToString:PHPhotosErrorDomain]) {
        d[@"photosError"] = @(e.code);
    }
    return d;
}

#pragma mark - Albums

static NSArray<NSString *> *allAlbumNames(void) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    PHFetchResult<PHAssetCollection *> *cols = [PHAssetCollection fetchAssetCollectionsWithType:PHAssetCollectionTypeAlbum subtype:PHAssetCollectionSubtypeAny options:nil];
    for (PHAssetCollection *c in cols) {
        if (c.localizedTitle.length) [names addObject:c.localizedTitle];
    }
    return names;
}

static PHAssetCollection *findAlbumNamed(NSString *name) {
    PHFetchResult<PHAssetCollection *> *cols = [PHAssetCollection fetchAssetCollectionsWithType:PHAssetCollectionTypeAlbum subtype:PHAssetCollectionSubtypeAny options:nil];
    NSString *needle = [name lowercaseString];
    for (PHAssetCollection *c in cols) {
        if ([[c.localizedTitle lowercaseString] isEqualToString:needle]) return c;
    }
    return nil;
}

static NSDictionary<NSString *, NSArray<NSString *> *> *albumMembershipMap(void) {
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *map = [NSMutableDictionary dictionary];
    PHFetchOptions *opts = [[PHFetchOptions alloc] init];
    opts.predicate = [NSPredicate predicateWithFormat:@"mediaType == %d", PHAssetMediaTypeVideo];
    PHFetchResult<PHAssetCollection *> *cols = [PHAssetCollection fetchAssetCollectionsWithType:PHAssetCollectionTypeAlbum subtype:PHAssetCollectionSubtypeAny options:nil];
    for (PHAssetCollection *col in cols) {
        PHFetchResult<PHAsset *> *assets = [PHAsset fetchAssetsInAssetCollection:col options:opts];
        NSString *title = col.localizedTitle ?: @"";
        for (PHAsset *a in assets) {
            NSMutableArray<NSString *> *titles = map[a.localIdentifier];
            if (!titles) {
                titles = [NSMutableArray array];
                map[a.localIdentifier] = titles;
            }
            [titles addObject:title];
        }
    }
    return map;
}

#pragma mark - Asset dictionaries

static NSString *resourceFilename(PHAssetResource *r) {
    @try {
        if ([r respondsToSelector:NSSelectorFromString(@"filename")]) {
            id f = [r valueForKey:@"filename"];
            if ([f isKindOfClass:[NSString class]] && [(NSString *)f length]) return f;
        }
    } @catch (NSException *e) {}
    @try {
        id f = [r valueForKey:@"originalFilename"];
        if ([f isKindOfClass:[NSString class]]) return f;
    } @catch (NSException *e) {}
    return @"";
}

static BOOL isInSharedLibrary(PHAsset *a) {
    @try {
        if ([a respondsToSelector:NSSelectorFromString(@"participatesInLibraryScope")]) {
            id v = [a valueForKey:@"participatesInLibraryScope"];
            if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
        }
    } @catch (NSException *e) {}
    return NO;
}

static NSDictionary *assetDict(PHAsset *a, NSArray<NSString *> *albums) {
    NSArray<PHAssetResource *> *res = [PHAssetResource assetResourcesForAsset:a];
    NSMutableArray *resources = [NSMutableArray array];
    for (PHAssetResource *r in res) {
        id size = [NSNull null];
        @try {
            id v = [r valueForKey:@"fileSize"];
            if ([v isKindOfClass:[NSNumber class]]) size = v;
        } @catch (NSException *e) {}
        id local = [NSNull null];
        @try {
            id v = [r valueForKey:@"locallyAvailable"];
            if ([v isKindOfClass:[NSNumber class]]) local = @([v boolValue]);
        } @catch (NSException *e) {}
        [resources addObject:@{
            @"type": @((long)r.type),
            @"filename": resourceFilename(r),
            @"size": size,
            @"locallyAvailable": local,
        }];
    }

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"uuid"] = a.localIdentifier;
    d[@"filename"] = res.firstObject ? resourceFilename(res.firstObject) : @"";
    d[@"creationDate"] = isoString(a.creationDate) ?: [NSNull null];
    d[@"modificationDate"] = isoString(a.modificationDate) ?: [NSNull null];
    d[@"duration"] = @(a.duration);
    d[@"favorite"] = @(a.isFavorite);
    CLLocation *loc = a.location;
    if (loc && (loc.coordinate.latitude != 0 || loc.coordinate.longitude != 0)) {
        d[@"latitude"] = @(loc.coordinate.latitude);
        d[@"longitude"] = @(loc.coordinate.longitude);
        d[@"altitude"] = @(loc.altitude);
    } else {
        d[@"latitude"] = [NSNull null];
        d[@"longitude"] = [NSNull null];
        d[@"altitude"] = [NSNull null];
    }
    d[@"hasAdjustments"] = @(a.hasAdjustments);
    d[@"pixelWidth"] = @(a.pixelWidth);
    d[@"pixelHeight"] = @(a.pixelHeight);
    d[@"mediaType"] = @((long)a.mediaType);
    d[@"mediaSubtypes"] = @((long long)a.mediaSubtypes);
    d[@"sourceType"] = @((long)a.sourceType);
    d[@"hidden"] = @(a.hidden);
    d[@"sharedLibrary"] = @(isInSharedLibrary(a));
    d[@"albums"] = albums ?: @[];
    d[@"resources"] = resources;
    return d;
}

#pragma mark - C API

const char *vv_auth_status(void) {
    @autoreleasepool {
        PHAuthorizationStatus s = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
        return toC(@{@"ok": @YES, @"status": statusString(s), @"raw": @((long)s)});
    }
}

const char *vv_auth_request(void) {
    @autoreleasepool {
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        __block PHAuthorizationStatus st = PHAuthorizationStatusNotDetermined;
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus s) {
            st = s;
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        return toC(@{@"ok": @YES, @"status": statusString(st), @"raw": @((long)st)});
    }
}

const char *vv_assets(const char *albumC) {
    @autoreleasepool {
        NSArray<NSString *> *all = allAlbumNames();
        NSString *album = albumC ? [NSString stringWithUTF8String:albumC] : nil;
        PHAssetCollection *col = nil;
        if (album.length) {
            col = findAlbumNamed(album);
            if (!col) {
                return toC(@{@"ok": @NO, @"error": @"album_not_found", @"albums": all});
            }
        }
        PHFetchOptions *opts = [[PHFetchOptions alloc] init];
        opts.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"creationDate" ascending:YES]];
        opts.predicate = [NSPredicate predicateWithFormat:@"mediaType == %d", PHAssetMediaTypeVideo];
        opts.includeHiddenAssets = YES;
        PHFetchResult<PHAsset *> *fetch = col
            ? [PHAsset fetchAssetsInAssetCollection:col options:opts]
            : [PHAsset fetchAssetsWithMediaType:PHAssetMediaTypeVideo options:opts];
        NSDictionary<NSString *, NSArray<NSString *> *> *membership = albumMembershipMap();
        NSMutableArray *arr = [NSMutableArray arrayWithCapacity:fetch.count];
        for (PHAsset *a in fetch) {
            NSArray<NSString *> *albums = membership[a.localIdentifier] ?: @[];
            [arr addObject:assetDict(a, albums)];
        }
        return toC(@{@"ok": @YES, @"albums": all, @"assets": arr});
    }
}

const char *vv_export_resource(const char *uuidC, int type, const char *pathC) {
    @autoreleasepool {
        NSString *uuid = [NSString stringWithUTF8String:uuidC];
        NSString *path = [NSString stringWithUTF8String:pathC];
        PHAsset *a = [PHAsset fetchAssetsWithLocalIdentifiers:@[uuid] options:nil].firstObject;
        if (!a) return toC(@{@"ok": @NO, @"error": @"资产不存在"});
        PHAssetResource *chosen = nil;
        for (PHAssetResource *r in [PHAssetResource assetResourcesForAsset:a]) {
            if ((int)r.type == type) { chosen = r; break; }
        }
        if (!chosen) return toC(@{@"ok": @NO, @"error": @"找不到视频资源"});

        PHAssetResourceRequestOptions *opts = [[PHAssetResourceRequestOptions alloc] init];
        opts.networkAccessAllowed = YES;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        __block NSError *writeErr = nil;
        [[PHAssetResourceManager defaultManager] writeDataForAssetResource:chosen
                                                                     toFile:[NSURL fileURLWithPath:path]
                                                                    options:opts
                                                          completionHandler:^(NSError *err) {
            writeErr = err;
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        if (writeErr) {
            return toC(errorDict(writeErr, @"导出失败"));
        }
        return toC(@{@"ok": @YES});
    }
}

static void addToAlbum(NSString *name, PHObjectPlaceholder *ph) {
    PHAssetCollection *existing = findAlbumNamed(name);
    if (existing) {
        PHAssetCollectionChangeRequest *req = [PHAssetCollectionChangeRequest changeRequestForAssetCollection:existing];
        [req addAssets:@[ph]];
    } else {
        PHAssetCollectionChangeRequest *req = [PHAssetCollectionChangeRequest creationRequestForAssetCollectionWithTitle:name];
        [req addAssets:@[ph]];
    }
}

const char *vv_import(const char *specPathC) {
    @autoreleasepool {
        NSString *specPath = [NSString stringWithUTF8String:specPathC];
        NSData *data = [NSData dataWithContentsOfFile:specPath];
        if (!data) return toC(@{@"ok": @NO, @"error": @"无法读取导入参数"});
        NSError *jsonErr = nil;
        NSDictionary *spec = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
        if (![spec isKindOfClass:[NSDictionary class]]) return toC(@{@"ok": @NO, @"error": @"导入参数格式错误"});

        NSString *path = spec[@"path"];
        NSString *filename = spec[@"filename"];
        NSDate *creation = parseISO(spec[@"creationDate"]);
        BOOL favorite = [spec[@"favorite"] boolValue];
        NSNumber *lat = [spec[@"latitude"] isKindOfClass:[NSNumber class]] ? spec[@"latitude"] : nil;
        NSNumber *lon = [spec[@"longitude"] isKindOfClass:[NSNumber class]] ? spec[@"longitude"] : nil;
        NSNumber *alt = [spec[@"altitude"] isKindOfClass:[NSNumber class]] ? spec[@"altitude"] : nil;
        NSArray<NSString *> *albums = [spec[@"albums"] isKindOfClass:[NSArray class]] ? spec[@"albums"] : @[];
        BOOL isVideo = [spec[@"isVideo"] boolValue];

        __block NSString *newID = nil;
        NSError *error = nil;
        BOOL ok = [[PHPhotoLibrary sharedPhotoLibrary] performChangesAndWait:^{
            PHAssetCreationRequest *req = [PHAssetCreationRequest creationRequestForAsset];
            if (creation) req.creationDate = creation;
            req.favorite = favorite;
            if (lat && lon && creation) {
                CLLocationCoordinate2D coord = CLLocationCoordinate2DMake(lat.doubleValue, lon.doubleValue);
                req.location = [[CLLocation alloc] initWithCoordinate:coord
                                                              altitude:alt ? alt.doubleValue : 0
                                                    horizontalAccuracy:10
                                                      verticalAccuracy:10
                                                             timestamp:creation];
            }
            PHAssetResourceCreationOptions *ropts = [[PHAssetResourceCreationOptions alloc] init];
            if (filename.length) ropts.originalFilename = filename;
            PHAssetResourceType rtype = isVideo ? PHAssetResourceTypeVideo : PHAssetResourceTypePhoto;
            [req addResourceWithType:rtype fileURL:[NSURL fileURLWithPath:path] options:ropts];
            PHObjectPlaceholder *ph = req.placeholderForCreatedAsset;
            if (ph) {
                newID = ph.localIdentifier;
                for (NSString *name in albums) {
                    addToAlbum(name, ph);
                }
            }
        } error:&error];

        if (!ok || error) {
            return toC(errorDict(error, @"导入失败"));
        }
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        out[@"ok"] = @YES;
        out[@"localIdentifier"] = newID ?: @"";
        if (newID.length) {
            PHAsset *created = [PHAsset fetchAssetsWithLocalIdentifiers:@[newID] options:nil].firstObject;
            out[@"shownCreationDate"] = isoString(created.creationDate) ?: [NSNull null];
        } else {
            out[@"shownCreationDate"] = [NSNull null];
        }
        return toC(out);
    }
}

static NSArray<NSString *> *parseUUIDJSON(const char *uuidsJson, NSString **errorOut) {
    if (!uuidsJson) return @[];
    NSData *d = [NSData dataWithBytes:uuidsJson length:strlen(uuidsJson)];
    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:&err];
    if (![obj isKindOfClass:[NSArray class]]) { *errorOut = @"uuid 列表格式错误"; return nil; }
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (id v in (NSArray *)obj) {
        if ([v isKindOfClass:[NSString class]]) [out addObject:v];
    }
    return out;
}

const char *vv_fetch(const char *uuidsJson) {
    @autoreleasepool {
        NSString *err = nil;
        NSArray<NSString *> *ids = parseUUIDJSON(uuidsJson, &err);
        if (!ids) return toC(@{@"ok": @NO, @"error": err});
        if (ids.count == 0) return toC(@{@"ok": @YES, @"assets": @[]});
        PHFetchResult<PHAsset *> *fetch = [PHAsset fetchAssetsWithLocalIdentifiers:ids options:nil];
        NSDictionary<NSString *, NSArray<NSString *> *> *membership = albumMembershipMap();
        NSMutableArray *arr = [NSMutableArray arrayWithCapacity:fetch.count];
        for (PHAsset *a in fetch) {
            [arr addObject:assetDict(a, membership[a.localIdentifier] ?: @[])];
        }
        return toC(@{@"ok": @YES, @"assets": arr});
    }
}

const char *vv_delete(const char *uuidsJson) {
    @autoreleasepool {
        NSString *err = nil;
        NSArray<NSString *> *ids = parseUUIDJSON(uuidsJson, &err);
        if (!ids) return toC(@{@"ok": @NO, @"error": err});
        PHFetchResult<PHAsset *> *fetch = [PHAsset fetchAssetsWithLocalIdentifiers:ids options:nil];
        NSMutableArray<PHAsset *> *assets = [NSMutableArray array];
        for (PHAsset *a in fetch) [assets addObject:a];
        if (assets.count == 0) return toC(@{@"ok": @YES, @"deleted": @0});
        NSError *error = nil;
        BOOL ok = [[PHPhotoLibrary sharedPhotoLibrary] performChangesAndWait:^{
            [PHAssetChangeRequest deleteAssets:assets];
        } error:&error];
        if (!ok || error) return toC(errorDict(error, @"删除失败"));
        return toC(@{@"ok": @YES, @"deleted": @(assets.count)});
    }
}

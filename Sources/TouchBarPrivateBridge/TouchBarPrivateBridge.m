#import "TouchBarPrivateBridge.h"

#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <sqlite3.h>

typedef void (*CTBPresenceFunction)(NSString *, BOOL);
typedef void (*CTBCloseBoxFunction)(BOOL);

static void *CTBFrameworkHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY | RTLD_LOCAL);
    });
    return handle;
}

static void *CTBSymbol(const char *name) {
    void *handle = CTBFrameworkHandle();
    return handle == NULL ? NULL : dlsym(handle, name);
}

bool CTBPrivateTouchBarAvailable(void) {
    Class itemClass = NSClassFromString(@"NSTouchBarItem");
    Class barClass = NSClassFromString(@"NSTouchBar");
    SEL addSelector = NSSelectorFromString(@"addSystemTrayItem:");
    SEL presentSelector = NSSelectorFromString(@"presentSystemModalTouchBar:systemTrayItemIdentifier:");
    SEL presentPlacementSelector = NSSelectorFromString(@"presentSystemModalTouchBar:placement:systemTrayItemIdentifier:");
    return CTBSymbol("DFRElementSetControlStripPresenceForIdentifier") != NULL
        && itemClass != Nil
        && [itemClass respondsToSelector:addSelector]
        && barClass != Nil
        && ([barClass respondsToSelector:presentSelector] || [barClass respondsToSelector:presentPlacementSelector]);
}

void CTBSetControlStripPresence(NSString *identifier, bool present) {
    CTBPresenceFunction function = (CTBPresenceFunction)CTBSymbol("DFRElementSetControlStripPresenceForIdentifier");
    if (function != NULL) {
        function(identifier, present ? YES : NO);
    }
}

void CTBSetSystemModalShowsCloseBox(bool showsCloseBox) {
    CTBCloseBoxFunction function = (CTBCloseBoxFunction)CTBSymbol("DFRSystemModalShowsCloseBoxWhenFrontMost");
    if (function != NULL) {
        function(showsCloseBox ? YES : NO);
    }
}

bool CTBAddSystemTrayItem(NSTouchBarItem *item) {
    Class itemClass = NSClassFromString(@"NSTouchBarItem");
    SEL selector = NSSelectorFromString(@"addSystemTrayItem:");
    if (itemClass == Nil || ![itemClass respondsToSelector:selector]) {
        return false;
    }
    ((void (*)(id, SEL, id))objc_msgSend)(itemClass, selector, item);
    return true;
}

void CTBRemoveSystemTrayItem(NSTouchBarItem *item) {
    Class itemClass = NSClassFromString(@"NSTouchBarItem");
    SEL selector = NSSelectorFromString(@"removeSystemTrayItem:");
    if (itemClass != Nil && [itemClass respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(itemClass, selector, item);
    }
}

bool CTBPresentSystemModalTouchBar(NSTouchBar *touchBar, NSString *identifier) {
    Class barClass = NSClassFromString(@"NSTouchBar");
    if (barClass == Nil) {
        return false;
    }

    SEL placementSelector = NSSelectorFromString(@"presentSystemModalTouchBar:placement:systemTrayItemIdentifier:");
    if ([barClass respondsToSelector:placementSelector]) {
        ((void (*)(id, SEL, id, NSInteger, id))objc_msgSend)(barClass, placementSelector, touchBar, 1, identifier);
        return true;
    }

    SEL selector = NSSelectorFromString(@"presentSystemModalTouchBar:systemTrayItemIdentifier:");
    if ([barClass respondsToSelector:selector]) {
        ((void (*)(id, SEL, id, id))objc_msgSend)(barClass, selector, touchBar, identifier);
        return true;
    }

    SEL legacySelector = NSSelectorFromString(@"presentSystemModalFunctionBar:systemTrayItemIdentifier:");
    if ([barClass respondsToSelector:legacySelector]) {
        ((void (*)(id, SEL, id, id))objc_msgSend)(barClass, legacySelector, touchBar, identifier);
        return true;
    }
    return false;
}

void CTBDismissSystemModalTouchBar(NSTouchBar *touchBar) {
    Class barClass = NSClassFromString(@"NSTouchBar");
    for (NSString *selectorName in @[@"dismissSystemModalTouchBar:", @"dismissSystemModalFunctionBar:"]) {
        SEL selector = NSSelectorFromString(selectorName);
        if (barClass != Nil && [barClass respondsToSelector:selector]) {
            ((void (*)(id, SEL, id))objc_msgSend)(barClass, selector, touchBar);
            return;
        }
    }
}

typedef Boolean (*CTBMediaCommandFunction)(NSInteger, id _Nullable);

static void *CTBMediaRemoteHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY | RTLD_LOCAL);
    });
    return handle;
}

static CTBMediaCommandFunction CTBMediaCommandSymbol(void) {
    void *handle = CTBMediaRemoteHandle();
    return handle == NULL ? NULL : (CTBMediaCommandFunction)dlsym(handle, "MRMediaRemoteSendCommand");
}

bool CTBMediaRemoteAvailable(void) {
    if (CTBMediaCommandSymbol() != NULL) {
        return true;
    }
    Class controllerClass = NSClassFromString(@"MRNowPlayingController");
    SEL routeSelector = NSSelectorFromString(@"localRouteController");
    SEL commandSelector = NSSelectorFromString(@"sendCommand:options:completion:");
    if (controllerClass == Nil || ![controllerClass respondsToSelector:routeSelector]) {
        return false;
    }
    id controller = ((id (*)(id, SEL))objc_msgSend)(controllerClass, routeSelector);
    return controller != nil && [controller respondsToSelector:commandSelector];
}

bool CTBSendMediaCommand(NSInteger command) {
    if (command < 0 || command > 5) {
        return false;
    }
    CTBMediaCommandFunction function = CTBMediaCommandSymbol();
    if (function != NULL && function(command, nil)) {
        return true;
    }

    Class controllerClass = NSClassFromString(@"MRNowPlayingController");
    SEL routeSelector = NSSelectorFromString(@"localRouteController");
    SEL commandSelector = NSSelectorFromString(@"sendCommand:options:completion:");
    if (controllerClass == Nil || ![controllerClass respondsToSelector:routeSelector]) {
        return false;
    }
    id controller = ((id (*)(id, SEL))objc_msgSend)(controllerClass, routeSelector);
    if (controller == nil || ![controller respondsToSelector:commandSelector]) {
        return false;
    }
    ((void (*)(id, SEL, NSInteger, id, id))objc_msgSend)(controller, commandSelector, command, @{}, nil);
    return true;
}

void CTBReadMediaPlaybackState(void (^completion)(bool known, bool playing)) {
    void *handle = CTBMediaRemoteHandle();
    typedef void (*GetPlaying)(dispatch_queue_t, void (^)(Boolean));
    GetPlaying getPlaying = handle == NULL ? NULL : (GetPlaying)dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    if (getPlaying == NULL) {
        completion(false, false);
        return;
    }

    __block bool delivered = false;
    getPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
        if (delivered) return;
        delivered = true;
        completion(true, playing);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (delivered) return;
        delivered = true;
        completion(false, false);
    });
}

static NSString *CTBTextColumn(sqlite3_stmt *statement, int column) {
    const unsigned char *text = sqlite3_column_text(statement, column);
    return text == NULL ? @"" : [NSString stringWithUTF8String:(const char *)text];
}

static NSString *CTBLatestNumberedSQLitePath(NSString *directory, NSString *prefix, NSString *fallbackName) {
    static os_unfair_lock cacheLock = OS_UNFAIR_LOCK_INIT;
    static NSMutableDictionary<NSString *, NSString *> *cachedPaths = nil;
    static NSMutableDictionary<NSString *, NSNumber *> *cachedTimes = nil;

    NSString *cacheKey = [NSString stringWithFormat:@"%@|%@", directory, prefix];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();

    os_unfair_lock_lock(&cacheLock);
    if (cachedPaths == nil) {
        cachedPaths = [NSMutableDictionary dictionary];
        cachedTimes = [NSMutableDictionary dictionary];
    }
    NSNumber *lastChecked = cachedTimes[cacheKey];
    NSString *cachedPath = cachedPaths[cacheKey];
    if (lastChecked != nil && cachedPath != nil && (now - lastChecked.doubleValue) < 15.0) {
        NSString *result = cachedPath;
        os_unfair_lock_unlock(&cacheLock);
        return result;
    }
    os_unfair_lock_unlock(&cacheLock);

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:directory error:nil];
    NSInteger bestVersion = -1;
    NSString *bestName = nil;
    for (NSString *entry in entries) {
        if (![entry hasPrefix:prefix] || ![entry hasSuffix:@".sqlite"]) continue;
        NSRange numberRange = NSMakeRange(prefix.length, entry.length - prefix.length - 7);
        if (numberRange.length == 0) continue;
        NSString *numberPart = [entry substringWithRange:numberRange];
        NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
        if ([numberPart rangeOfCharacterFromSet:nonDigits].location != NSNotFound) continue;
        NSInteger version = numberPart.integerValue;
        if (version > bestVersion) {
            bestVersion = version;
            bestName = entry;
        }
    }
    NSString *resolved = [directory stringByAppendingPathComponent:(bestName ?: fallbackName)];

    os_unfair_lock_lock(&cacheLock);
    cachedPaths[cacheKey] = resolved;
    cachedTimes[cacheKey] = @(now);
    os_unfair_lock_unlock(&cacheLock);
    return resolved;
}

static NSString *CTBQueryCatalogTitle(sqlite3_stmt *statement, NSString *threadID) {
    if (statement == NULL || threadID.length == 0) return @"";
    sqlite3_reset(statement);
    sqlite3_clear_bindings(statement);
    sqlite3_bind_text(statement, 1, threadID.UTF8String, -1, SQLITE_TRANSIENT);
    if (sqlite3_step(statement) == SQLITE_ROW) {
        return CTBTextColumn(statement, 0);
    }
    return @"";
}

NSArray<NSDictionary<NSString *, id> *> *CTBReadRecentCodexActivity(NSTimeInterval recentSeconds) {
    NSString *codexDirectory = [NSHomeDirectory() stringByAppendingPathComponent:@".codex"];
    NSString *logsPath = CTBLatestNumberedSQLitePath(codexDirectory, @"logs_", @"logs_2.sqlite");
    NSString *statePath = CTBLatestNumberedSQLitePath(codexDirectory, @"state_", @"state_5.sqlite");
    NSString *catalogPath = [codexDirectory stringByAppendingPathComponent:@"sqlite/codex.db"];
    NSString *legacyCatalogPath = [codexDirectory stringByAppendingPathComponent:@"sqlite/codex-dev.db"];
    sqlite3 *logs = NULL;
    sqlite3 *state = NULL;
    sqlite3 *catalog = NULL;
    sqlite3 *legacyCatalog = NULL;
    NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray array];

    int flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX;
    if (sqlite3_open_v2(logsPath.fileSystemRepresentation, &logs, flags, NULL) != SQLITE_OK ||
        sqlite3_open_v2(statePath.fileSystemRepresentation, &state, flags, NULL) != SQLITE_OK) {
        if (logs != NULL) sqlite3_close(logs);
        if (state != NULL) sqlite3_close(state);
        return rows;
    }
    sqlite3_busy_timeout(logs, 150);
    sqlite3_busy_timeout(state, 150);

    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:catalogPath] &&
        sqlite3_open_v2(catalogPath.fileSystemRepresentation, &catalog, flags, NULL) == SQLITE_OK) {
        sqlite3_busy_timeout(catalog, 150);
    } else if (catalog != NULL) {
        sqlite3_close(catalog);
        catalog = NULL;
    }
    if ([fm fileExistsAtPath:legacyCatalogPath] &&
        sqlite3_open_v2(legacyCatalogPath.fileSystemRepresentation, &legacyCatalog, flags, NULL) == SQLITE_OK) {
        sqlite3_busy_timeout(legacyCatalog, 150);
    } else if (legacyCatalog != NULL) {
        sqlite3_close(legacyCatalog);
        legacyCatalog = NULL;
    }

    const char *activeTurnsSQL =
        "SELECT thread_id, MAX(observed_at_ms) FROM active_chat_turns GROUP BY thread_id";
    const char *activitySQL =
        "SELECT thread_id, MAX(ts) FROM logs "
        "WHERE thread_id IS NOT NULL AND ts >= CAST(strftime('%s','now') AS INTEGER) - ? "
        "AND target IN ('codex_core::stream_events_utils','codex_core::session::turn',"
        "'codex_core::session::world_state','codex_core::tools::parallel','codex_goal_extension::runtime') "
        "GROUP BY thread_id ORDER BY MAX(ts) DESC LIMIT 16";
    const char *lastLogSQL =
        "SELECT ts FROM logs WHERE thread_id = ? ORDER BY ts DESC LIMIT 1";
    const char *exitSQL =
        "SELECT 1 FROM logs WHERE thread_id = ? AND ts >= ? AND ("
        "(target = 'codex_core::session::handlers' AND "
        "(feedback_log_body LIKE '%Agent loop exited%' OR feedback_log_body LIKE '%Shutting down Codex instance%')) OR "
        "(target = 'codex_app_server::thread_state' AND feedback_log_body LIKE '%clearing thread listener%')"
        ") LIMIT 1";
    const char *modernThreadSQL =
        "SELECT cwd, source, COALESCE(name, ''), COALESCE(attached_thread_parent_id, '') "
        "FROM threads WHERE id = ? LIMIT 1";
    const char *legacyThreadSQL =
        "SELECT cwd, source FROM threads WHERE id = ? LIMIT 1";
    const char *catalogSQL =
        "SELECT display_title FROM local_thread_catalog "
        "WHERE thread_id = ? AND length(trim(display_title)) > 0 "
        "ORDER BY CASE WHEN host_id = 'local' THEN 0 ELSE 1 END, source_recency_at DESC LIMIT 1";

    sqlite3_stmt *activeTurnsStatement = NULL;
    sqlite3_stmt *activityStatement = NULL;
    sqlite3_stmt *lastLogStatement = NULL;
    sqlite3_stmt *exitStatement = NULL;
    sqlite3_stmt *threadStatement = NULL;
    sqlite3_stmt *catalogStatement = NULL;
    sqlite3_stmt *legacyCatalogStatement = NULL;
    bool hasModernThreadColumns = false;
    bool hasActiveTurnsTable = false;

    NSMutableDictionary<NSString *, NSNumber *> *activeTurnStartByID = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *logUpdatedByID = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *candidateIDs = [NSMutableArray array];

    if (catalog != NULL) {
        sqlite3_prepare_v2(catalog, catalogSQL, -1, &catalogStatement, NULL);
        if (sqlite3_prepare_v2(catalog, activeTurnsSQL, -1, &activeTurnsStatement, NULL) == SQLITE_OK) {
            hasActiveTurnsTable = true;
            while (sqlite3_step(activeTurnsStatement) == SQLITE_ROW) {
                NSString *threadID = CTBTextColumn(activeTurnsStatement, 0);
                sqlite3_int64 rawObserved = sqlite3_column_int64(activeTurnsStatement, 1);
                if (threadID.length == 0 || rawObserved <= 0) continue;
                double observedSeconds = rawObserved > 100000000000LL
                    ? ((double)rawObserved / 1000.0)
                    : (double)rawObserved;
                activeTurnStartByID[threadID] = @(observedSeconds);
                if (![candidateIDs containsObject:threadID]) {
                    [candidateIDs addObject:threadID];
                }
            }
        }
    }
    if (legacyCatalog != NULL) {
        sqlite3_prepare_v2(legacyCatalog, catalogSQL, -1, &legacyCatalogStatement, NULL);
    }

    if (sqlite3_prepare_v2(state, modernThreadSQL, -1, &threadStatement, NULL) == SQLITE_OK) {
        hasModernThreadColumns = true;
    } else {
        sqlite3_prepare_v2(state, legacyThreadSQL, -1, &threadStatement, NULL);
    }
    sqlite3_prepare_v2(logs, lastLogSQL, -1, &lastLogStatement, NULL);
    sqlite3_prepare_v2(logs, exitSQL, -1, &exitStatement, NULL);

    if (sqlite3_prepare_v2(logs, activitySQL, -1, &activityStatement, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(activityStatement, 1, (sqlite3_int64)MAX(10, MIN(600, recentSeconds)));
        while (sqlite3_step(activityStatement) == SQLITE_ROW) {
            NSString *threadID = CTBTextColumn(activityStatement, 0);
            sqlite3_int64 updatedAt = sqlite3_column_int64(activityStatement, 1);
            if (threadID.length == 0) continue;
            logUpdatedByID[threadID] = @((double)updatedAt);
            if (![candidateIDs containsObject:threadID]) {
                [candidateIDs addObject:threadID];
            }
        }
    }

    double nowSeconds = [[NSDate date] timeIntervalSince1970];

    if (threadStatement != NULL) {
        for (NSString *threadID in candidateIDs) {
            NSNumber *activeStartNumber = activeTurnStartByID[threadID];
            bool isActiveTurn = (activeStartNumber != nil);
            NSNumber *logUpdatedNumber = logUpdatedByID[threadID];

            if (isActiveTurn && logUpdatedNumber == nil && lastLogStatement != NULL) {
                sqlite3_reset(lastLogStatement);
                sqlite3_clear_bindings(lastLogStatement);
                sqlite3_bind_text(lastLogStatement, 1, threadID.UTF8String, -1, SQLITE_TRANSIENT);
                if (sqlite3_step(lastLogStatement) == SQLITE_ROW) {
                    logUpdatedNumber = @((double)sqlite3_column_int64(lastLogStatement, 0));
                }
            }

            double updatedSeconds = 0;
            if (isActiveTurn) {
                double started = activeStartNumber.doubleValue;
                double lastLog = logUpdatedNumber != nil ? logUpdatedNumber.doubleValue : started;
                updatedSeconds = MAX(started, lastLog);
                // Ignore orphaned active_chat_turns rows left behind by an old crash.
                if ((nowSeconds - updatedSeconds) > 900.0) {
                    continue;
                }
            } else if (logUpdatedNumber != nil) {
                updatedSeconds = logUpdatedNumber.doubleValue;
                if (exitStatement != NULL) {
                    sqlite3_reset(exitStatement);
                    sqlite3_clear_bindings(exitStatement);
                    sqlite3_bind_text(exitStatement, 1, threadID.UTF8String, -1, SQLITE_TRANSIENT);
                    sqlite3_bind_int64(exitStatement, 2, (sqlite3_int64)updatedSeconds);
                    if (sqlite3_step(exitStatement) == SQLITE_ROW) {
                        continue;
                    }
                }
            } else {
                continue;
            }

            sqlite3_reset(threadStatement);
            sqlite3_clear_bindings(threadStatement);
            sqlite3_bind_text(threadStatement, 1, threadID.UTF8String, -1, SQLITE_TRANSIENT);
            if (sqlite3_step(threadStatement) != SQLITE_ROW) continue;

            NSString *cwd = CTBTextColumn(threadStatement, 0);
            NSString *source = CTBTextColumn(threadStatement, 1);
            if ([source rangeOfString:@"subagent" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                continue;
            }
            NSString *explicitName = @"";
            if (hasModernThreadColumns) {
                explicitName = CTBTextColumn(threadStatement, 2);
                NSString *attachedParent = CTBTextColumn(threadStatement, 3);
                if (attachedParent.length > 0) {
                    continue;
                }
            }

            NSString *rawTitle = CTBQueryCatalogTitle(catalogStatement, threadID);
            if (rawTitle.length == 0) {
                rawTitle = CTBQueryCatalogTitle(legacyCatalogStatement, threadID);
            }
            if (rawTitle.length == 0 && explicitName.length > 0) {
                rawTitle = explicitName;
            }

            NSString *workspace = cwd.lastPathComponent.length > 0 ? cwd.lastPathComponent : @"Codex";
            NSMutableDictionary<NSString *, id> *entry = [NSMutableDictionary dictionaryWithDictionary:@{
                @"id": threadID,
                @"rawTitle": rawTitle,
                @"explicitName": explicitName,
                @"workspace": workspace,
                @"source": source,
                @"updatedAt": @(updatedSeconds),
                @"isActiveTurn": @(isActiveTurn),
                @"hasActiveTurnsTable": @(hasActiveTurnsTable),
            }];
            if (activeStartNumber != nil) {
                entry[@"startedAt"] = activeStartNumber;
            }
            [rows addObject:entry];
            if (rows.count >= 12) break;
        }
    }

    if (activeTurnsStatement != NULL) sqlite3_finalize(activeTurnsStatement);
    if (activityStatement != NULL) sqlite3_finalize(activityStatement);
    if (lastLogStatement != NULL) sqlite3_finalize(lastLogStatement);
    if (exitStatement != NULL) sqlite3_finalize(exitStatement);
    if (threadStatement != NULL) sqlite3_finalize(threadStatement);
    if (catalogStatement != NULL) sqlite3_finalize(catalogStatement);
    if (legacyCatalogStatement != NULL) sqlite3_finalize(legacyCatalogStatement);
    sqlite3_close(logs);
    sqlite3_close(state);
    if (catalog != NULL) sqlite3_close(catalog);
    if (legacyCatalog != NULL) sqlite3_close(legacyCatalog);
    return rows;
}

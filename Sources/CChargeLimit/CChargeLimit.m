#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import "CChargeLimit.h"

// Loaded by name, so the rest of the app still works on a macOS without it.
@protocol WWChargeClient
- (instancetype)initWithClientName:(NSString *)name;
- (BOOL)isMCLSupported;
- (NSArray<NSNumber *> *)availableChargeLimitsWithError:(NSError **)error;
- (unsigned char)getMCLLimitWithError:(NSError **)error;
- (BOOL)setMCLLimit:(unsigned char)limit error:(NSError **)error;
@end

static id<WWChargeClient> client(void) {
    static id<WWChargeClient> shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_LAZY);
        Class found = NSClassFromString(@"PowerUISmartChargeClient");
        for (NSString *name in @[@"initWithClientName:", @"isMCLSupported", @"availableChargeLimitsWithError:",
                                 @"getMCLLimitWithError:", @"setMCLLimit:error:"])
            if (![found instancesRespondToSelector:NSSelectorFromString(name)]) return;
        id<WWChargeClient> made = [(id<WWChargeClient>)[found alloc] initWithClientName:@"Wattwind"];
        if ([made isMCLSupported]) shared = made;
    });
    return shared;
}

int WWChargeLimitChoices(int *limits, int capacity) {
    @autoreleasepool {
        @try {
            NSArray *found = [[client() availableChargeLimitsWithError:NULL] sortedArrayUsingSelector:@selector(compare:)];
            int count = 0;
            for (NSNumber *limit in found) if (count < capacity) limits[count++] = limit.intValue;
            return count;
        } @catch (NSException *problem) { return 0; }
    }
}

int WWChargeLimitGet(void) {
    @autoreleasepool {
        @try {
            if (!client()) return -1;
            NSError *error = nil;
            int limit = [client() getMCLLimitWithError:&error];
            return error || limit < 1 || limit > 100 ? -1 : limit;
        } @catch (NSException *problem) { return -1; }
    }
}

bool WWChargeLimitSet(int percent) {
    @autoreleasepool {
        @try {
            if (!client() || percent < 1 || percent > 100) return false;
            NSError *error = nil;
            return [client() setMCLLimit:(unsigned char)percent error:&error] && WWChargeLimitGet() == percent;
        } @catch (NSException *problem) { return false; }
    }
}

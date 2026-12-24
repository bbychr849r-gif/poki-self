#import "Delivery.h"
#import <Foundation/Foundation.h>

// Only the input payload is synthetic. Delivery uses the SDK's Objective-C delegate selector.
@interface TestNotification : NSObject
@property(nonatomic, strong) UNNotificationRequest *request;
@end
@implementation TestNotification
@end
@interface TestResponse : NSObject
@property(nonatomic, strong) TestNotification *notification;
@property(nonatomic, copy) NSString *actionIdentifier;
@end
@implementation TestResponse
@end

static NSUInteger completedSubmissions = 0;
static NSUInteger completedResponses = 0;

void recordApprovalSubmission(BOOL approved, BOOL stopAsking, BOOL waitForIslandCollapse) {
    // The expected decisions are Allow, Deny, Don't Ask Again, in order.
    if (!NSThread.isMainThread || completedSubmissions >= 3 ||
        approved != (completedSubmissions != 1) ||
        stopAsking != (completedSubmissions == 2) ||
        waitForIslandCollapse) {
        fprintf(stderr, "FAIL: unexpected approval submission (case %lu)\n", (unsigned long)completedSubmissions);
        exit(1);
    }
    completedSubmissions++;
}

static void deliver(id<UNUserNotificationCenterDelegate> delegate, NSUInteger index) {
    NSArray *actions = @[UNNotificationDefaultActionIdentifier, @"approval.allow", @"approval.deny", @"approval.stop", @"unknown", @"approval.allow"];
    if (index == actions.count) {
        puts("PASS: notification responses complete on the main thread");
        exit(0);
    }
    UNMutableNotificationContent *content = [UNMutableNotificationContent new];
    content.userInfo = index == 0 ? @{@"poki_link": @"poki://setup"} :
        index == 5 ? @{} : @{@"approval": @"test-approval"};
    TestNotification *notification = [TestNotification new];
    notification.request = [UNNotificationRequest requestWithIdentifier:@"test" content:content trigger:nil];
    TestResponse *response = [TestResponse new];
    response.notification = notification;
    response.actionIdentifier = actions[index];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [delegate userNotificationCenter:UNUserNotificationCenter.currentNotificationCenter
          didReceiveNotificationResponse:(UNNotificationResponse *)response
                   withCompletionHandler:^{
            if (!NSThread.isMainThread) {
                fprintf(stderr, "FAIL: notification response completion must run on main thread (case %lu)\n", (unsigned long)index);
                exit(1);
            }
            // The default/open and unknown actions and an approval without an
            // ID must not submit decisions. Every valid completion must occur
            // after its asynchronous approval submission returns.
            const NSUInteger expected[] = {0, 1, 2, 3, 3, 3};
            if (index != completedResponses || completedSubmissions != expected[index]) {
                fprintf(stderr, "FAIL: completion before approval finished or unexpected submission (case %lu)\n", (unsigned long)index);
                exit(1);
            }
            completedResponses++;
            deliver(delegate, index + 1);
        }];
    });
}
void checkNotificationResponses(id<UNUserNotificationCenterDelegate> delegate) {
    deliver(delegate, 0);
}

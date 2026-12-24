#import <UserNotifications/UserNotifications.h>
void checkNotificationResponses(id<UNUserNotificationCenterDelegate> delegate);

// Called by the Swift fixture only after its asynchronous submission completes.
void recordApprovalSubmission(BOOL approved, BOOL stopAsking, BOOL waitForIslandCollapse);

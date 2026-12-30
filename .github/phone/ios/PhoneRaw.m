// SPDX-License-Identifier: Apache-2.0
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

// Simulator only. No picker, download bridge, custom URL scheme or injected UI.
@interface PhoneRaw : UIResponder <UIApplicationDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation PhoneRaw
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    UIViewController *root = [UIViewController new];
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = root;
    [self.window makeKeyAndVisible];
    WKWebView *page = [[WKWebView alloc] initWithFrame:root.view.bounds];
    page.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [root.view addSubview:page];
    NSURL *url = [NSURL URLWithString:NSProcessInfo.processInfo.arguments.lastObject];
    if ([url.host isEqualToString:@"localhost"]) {
        [page loadRequest:[NSURLRequest requestWithURL:url]];
    }
    return YES;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(PhoneRaw.class));
    }
}

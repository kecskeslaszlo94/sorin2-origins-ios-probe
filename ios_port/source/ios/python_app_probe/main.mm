#import <UIKit/UIKit.h>
#include "Embedding.hpp"

@interface PythonProbeController : UIViewController
@property(nonatomic, strong) UILabel *status;
@property(nonatomic) BOOL started;
@end
@implementation PythonProbeController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    self.status = [[UILabel alloc] init];
    self.status.numberOfLines = 0;
    self.status.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.status.adjustsFontForContentSizeCategory = YES;
    self.status.translatesAutoresizingMaskIntoConstraints = NO;
    self.status.accessibilityIdentifier = @"python_probe_status";
    self.status.text = @"Origins Python-próba\n\nIndításra vár. Egyetlen interpreter-próba történik. Ez nem teljes stdlib- vagy játékpróba.";
    [scroll addSubview:self.status];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [self.status.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],
        [self.status.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20],
        [self.status.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:20],
        [self.status.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-20],
        [self.status.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40]
    ]];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.started) return;
    self.started = YES;
    self.status.text = @"Origins Python-próba\n\nCPython 2.7.18 inicializálása…";
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        NSString *home = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Python"];
        PythonProbeResult result = RunPythonProbe(home.fileSystemRepresentation,
                                                  NSBundle.mainBundle.executablePath.fileSystemRepresentation);
        NSString *details = [[NSString alloc] initWithBytes:result.details.data()
                                                    length:result.details.size() encoding:NSUTF8StringEncoding];
        self.status.text = [NSString stringWithFormat:@"Origins Python-próba: %@\n\n%@\n\nKorlát: ez csak core/import/C++/Unicode/leállítás próba. Teljes stdlib, natív modulok és játék még nincsenek igazolva.", result.passed ? @"PASS" : @"HIBA", details ?: @"A hibarészlet nem UTF-8."];
    });
}
@end

@interface PythonProbeScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@end
@implementation PythonProbeScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    (void)session; (void)options;
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [[PythonProbeController alloc] init];
    [self.window makeKeyAndVisible];
}
@end
@interface PythonProbeApp : UIResponder <UIApplicationDelegate>
@end
@implementation PythonProbeApp
@end
int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(PythonProbeApp.class)); }
}

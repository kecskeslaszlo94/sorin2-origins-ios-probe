#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#include "Renderer.hpp"
#include <cmath>

@interface GraphicsSurface : UIView
@end
@implementation GraphicsSurface
+ (Class)layerClass { return CAMetalLayer.class; }
@end

@interface GraphicsViewController : UIViewController {
    ProbeRenderer _renderer;
    BOOL _active;
    CGSize _lastSize;
    unsigned long _checksAtActivation;
}
@property(nonatomic, strong) GraphicsSurface *surface;
@property(nonatomic, strong) UILabel *status;
@property(nonatomic, strong) CADisplayLink *displayLink;
@property(nonatomic, copy) NSString *lifecycle;
@property(nonatomic) NSUInteger resumes;
@property(nonatomic) NSUInteger verifiedResumes;
@property(nonatomic) BOOL verifyingResume;
- (void)activateRendering;
- (void)pauseRendering;
- (void)refreshStatus;
@end

@implementation GraphicsViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.lifecycle = @"Indulás";
    UILabel *title = [[UILabel alloc] init];
    title.text = @"Origins · ES3 / Metal próba";
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    title.accessibilityTraits |= UIAccessibilityTraitHeader;
    self.surface = [[GraphicsSurface alloc] init];
    self.surface.accessibilityIdentifier = @"graphics_surface";
    self.surface.isAccessibilityElement = YES;
    self.surface.accessibilityLabel = @"Négyszínű textúrapróba";
    self.status = [[UILabel alloc] init];
    self.status.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    self.status.adjustsFontForContentSizeCategory = YES;
    self.status.numberOfLines = 0;
    self.status.accessibilityIdentifier = @"graphics_status";
    UILabel *instructions = [[UILabel alloc] init];
    instructions.text = @"Négy szín látszódjon: felül kék és sárga, alul piros és zöld. Fordítsd el a telefont, lépj a kezdőképernyőre, majd térj vissza. A pixel-PASS nem helyettesíti a látható kép és a visszatérés ellenőrzését.";
    instructions.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    instructions.adjustsFontForContentSizeCategory = YES;
    instructions.numberOfLines = 0;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        title, self.surface, self.status, instructions
    ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    [scroll addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-12],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32],
        [self.surface.heightAnchor constraintEqualToAnchor:safe.heightAnchor multiplier:0.38],
        [self.surface.heightAnchor constraintGreaterThanOrEqualToConstant:80]
    ]];
    [self refreshStatus];
}

- (void)updateDrawableSize {
    if (!self.surface.window) return;
    CGFloat scale = self.surface.window.screen.scale;
    self.surface.contentScaleFactor = scale;
    CAMetalLayer *layer = (CAMetalLayer *)self.surface.layer;
    CGSize size = CGSizeMake(std::floor(self.surface.bounds.size.width * scale),
                             std::floor(self.surface.bounds.size.height * scale));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.contentsScale = scale;
    layer.drawableSize = size;
    [CATransaction commit];
    if (!CGSizeEqualToSize(_lastSize, size)) {
        _lastSize = size;
        // ANGLE getSize() returns its cached drawable size until acquisition.
        // Recreate on real pixel-size changes so query/viewport/readback agree
        // from the first resized frame; do not sample the previous dimensions.
        if (_renderer.ready()) _renderer.shutdown();
        _renderer.requestCheck();
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateDrawableSize];
}

- (void)activateRendering {
    NSAssert(NSThread.isMainThread, @"EGL belongs to the main thread");
    [self loadViewIfNeeded];
    [self.view layoutIfNeeded];
    if (_active) return;
    _active = YES;
    _checksAtActivation = _renderer.checks;
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(drawFrame:)];
    self.displayLink.preferredFramesPerSecond = 30;
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)pauseRendering {
    NSAssert(NSThread.isMainThread, @"EGL belongs to the main thread");
    _active = NO;
    [self.displayLink invalidate];
    self.displayLink = nil;
    // Called before background entry. Never submit Metal/GL work in background.
    _renderer.shutdown();
}

- (void)drawFrame:(CADisplayLink *)link {
    (void)link;
    if (!_active || self.view.window.windowScene.activationState != UISceneActivationStateForegroundActive)
        return;
    [self updateDrawableSize];
    if (_lastSize.width < 8 || _lastSize.height < 8) return;
    if (!_renderer.ready() && !_renderer.initialize((__bridge void *)self.surface.layer)) {
        [self pauseRendering];
        [self refreshStatus];
        return;
    }
    if (!_renderer.draw()) {
        [self pauseRendering];
        [self refreshStatus];
        return;
    }
    if (self.verifyingResume && _renderer.checks > _checksAtActivation) {
        ++self.verifiedResumes;
        self.verifyingResume = NO;
    }
    // Keep diagnostic labels from forcing layout work on every frame.
    if (_renderer.frames % 30 == 1 || _renderer.checks > _checksAtActivation) {
        _checksAtActivation = _renderer.checks;
        [self refreshStatus];
    }
}

- (void)refreshStatus {
    NSString *error = _renderer.error.empty() ? @"" :
        [NSString stringWithFormat:@"\nHIBA: %s", _renderer.error.c_str()];
    self.status.text = [NSString stringWithFormat:
        @"Állapot: %@%@\nBeküldött képek: %lu · pixel-PASS: %lu\nD24S8-PASS: %lu · EGL: %d/%d · GL: %d/%d bit\nHáttérből visszatérés: %lu · új pixel+D24S8-PASS: %lu\nFelület: %d × %d\nGL_RENDERER: %s\nGL_VERSION: %s",
        self.lifecycle ?: @"Indulás", error, _renderer.frames, _renderer.checks,
        _renderer.depthStencilChecks, _renderer.configDepthBits, _renderer.configStencilBits,
        _renderer.depthBits, _renderer.stencilBits,
        (unsigned long)self.resumes, (unsigned long)self.verifiedResumes,
        _renderer.width, _renderer.height, _renderer.renderer.c_str(), _renderer.version.c_str()];
}
@end

@interface GraphicsSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) GraphicsViewController *probe;
@property(nonatomic) BOOL enteredBackground;
@end
@implementation GraphicsSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)options {
    (void)session; (void)options;
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    self.probe = [[GraphicsViewController alloc] init];
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = self.probe;
    [self.window makeKeyAndVisible];
}
- (void)sceneDidBecomeActive:(UIScene *)scene {
    (void)scene;
    self.probe.lifecycle = @"Aktív / grafikai próba";
    [self.probe activateRendering];
    [self.probe refreshStatus];
}
- (void)sceneWillResignActive:(UIScene *)scene {
    (void)scene;
    [self.probe pauseRendering];
    self.probe.lifecycle = @"Inaktív / renderelés leállítva";
    [self.probe refreshStatus];
}
- (void)sceneDidEnterBackground:(UIScene *)scene {
    (void)scene;
    self.enteredBackground = YES;
    self.probe.lifecycle = @"Háttérben / nincs GPU-munka";
    [self.probe refreshStatus];
}
- (void)sceneWillEnterForeground:(UIScene *)scene {
    (void)scene;
    if (self.enteredBackground) {
        ++self.probe.resumes;
        self.probe.verifyingResume = YES;
        self.enteredBackground = NO;
    }
    self.probe.lifecycle = @"Előtérbe lépés / új contextre vár";
    [self.probe refreshStatus];
}
- (void)sceneDidDisconnect:(UIScene *)scene {
    (void)scene;
    [self.probe pauseRendering];
    self.window = nil;
    self.probe = nil;
}
@end

@interface GraphicsAppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation GraphicsAppDelegate
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(GraphicsAppDelegate.class));
    }
}

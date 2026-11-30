#import "SillyTavernViewController.h"
#import "AppDelegate.h"
#import "ISHShellExecutor.h"
#import <WebKit/WebKit.h>

@interface SillyTavernViewController ()
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) NSMutableString *log;
@property (nonatomic, strong) NSTimer *probeTimer;
@property (nonatomic, strong) NSURLSession *probeSession;
@property (nonatomic) BOOL started;
@property (nonatomic) BOOL checking;
@property (nonatomic) BOOL pageLoaded;
@end

@implementation SillyTavernViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"SillyTavern";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.log = [NSMutableString new];
    self.webView = [[WKWebView alloc] initWithFrame:CGRectZero];
    self.webView.hidden = YES;
    self.logView = [UITextView new];
    self.logView.editable = NO;
    self.logView.hidden = YES;
    self.logView.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.statusLabel = [UILabel new];
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.text = @"Starting Linux…";
    for (UIView *view in @[self.webView, self.logView, self.statusLabel]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:view];
        [NSLayoutConstraint activateConstraints:@[
            [view.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
            [view.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
            [view.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
            [view.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        ]];
    }
    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:@"Log" style:UIBarButtonItemStylePlain target:self action:@selector(toggleLog)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(retry)],
    ];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"JIT" style:UIBarButtonItemStylePlain
                                                                         target:self action:@selector(enableJIT)];
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    configuration.timeoutIntervalForRequest = 2;
    self.probeSession = [NSURLSession sessionWithConfiguration:configuration];
    __weak typeof(self) weakSelf = self;
    [AppDelegate observeBoot:^(ISHBootPhase phase, double fraction, NSString *title, NSString *detail) {
        SillyTavernViewController *self = weakSelf;
        if (!self) return;
        if (phase == ISHBootPhaseRunning) {
            [self startServer];
        } else if (phase == ISHBootPhaseFailed) {
            self.statusLabel.text = [AppDelegate bootFailureMessage] ?: @"Linux failed to boot.";
        } else {
            self.statusLabel.text = [NSString stringWithFormat:@"%@\n%@", title ?: @"Starting Linux…", detail ?: @""];
        }
    }];
}

- (void)appendLog:(NSString *)line {
    [self.log appendFormat:@"%@\n", line];
    // Keep the on-screen log bounded during long sessions.
    if (self.log.length > 64000) [self.log deleteCharactersInRange:NSMakeRange(0, self.log.length - 48000)];
    if (!self.logView.hidden) self.logView.text = self.log;
}

- (void)startServer {
    if (self.started) return;
    self.started = YES;
    self.pageLoaded = NO;
    self.statusLabel.hidden = NO;
    self.statusLabel.text = @"Starting SillyTavern…\nFirst launch installs its dependencies. Open Log for progress.";
    __weak typeof(self) weakSelf = self;
    // Keep the shell alive as a parent: the ARM64 JIT has an immediate-exec caveat
    // documented in ISHLinuxHost.spawn. The guest launcher also runs Node as a child.
    int pid = [ISHShellExecutor executeCommand:@"/usr/local/bin/linpad-sillytavern\nexit $?"
        lineCallback:^(NSString *line, BOOL isStdErr) { [weakSelf appendLog:line]; }
        completion:^(ISHShellExecutionResult *result) {
            SillyTavernViewController *self = weakSelf;
            if (!self) return;
            [self.probeTimer invalidate];
            self.probeTimer = nil;
            self.started = NO;
            self.pageLoaded = NO;
            self.webView.hidden = YES;
            self.statusLabel.hidden = NO;
            self.statusLabel.text = @"SillyTavern stopped. Open Log for details, or tap Refresh to retry.";
            [self appendLog:[NSString stringWithFormat:@"Server wait status: %d", result.exitCode]];
        }];
    if (pid < 0) {
        self.started = NO;
        self.statusLabel.text = @"Could not start the Linux shell. Open Log for details.";
        [self appendLog:[NSString stringWithFormat:@"Shell start error: %d", pid]];
        return;
    }
    self.probeTimer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        [weakSelf probeServer];
    }];
    [self probeServer];
}

- (void)probeServer {
    if (self.checking || !self.started || self.pageLoaded) return;
    self.checking = YES;
    __weak typeof(self) weakSelf = self;
    NSURL *url = [NSURL URLWithString:@"http://127.0.0.1:8000/"];
    [[self.probeSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SillyTavernViewController *self = weakSelf;
            if (!self) return;
            self.checking = NO;
            NSInteger status = [(NSHTTPURLResponse *)response statusCode];
            if (error || !self.started || status < 200 || status >= 400) return;
            [self.probeTimer invalidate];
            self.probeTimer = nil;
            self.pageLoaded = YES;
            self.statusLabel.hidden = YES;
            self.webView.hidden = NO;
            [self.webView loadRequest:[NSURLRequest requestWithURL:url]];
        });
    }] resume];
}

- (void)retry {
    if (self.started) {
        if (self.pageLoaded) [self.webView reload];
        else [self probeServer];
    } else if ([AppDelegate bootPhase] == ISHBootPhaseRunning) {
        [self startServer];
    }
}

- (void)enableJIT { [AppDelegate retryFastMode]; }

- (void)toggleLog {
    self.logView.hidden = !self.logView.hidden;
    self.logView.text = self.log;
    if (!self.logView.hidden) [self.view bringSubviewToFront:self.logView];
}

- (void)dealloc {
    [self.probeTimer invalidate];
    [self.probeSession invalidateAndCancel];
}
@end

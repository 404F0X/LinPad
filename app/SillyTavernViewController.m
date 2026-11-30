#import "SillyTavernViewController.h"
#import "AppDelegate.h"
#import "ISHShellExecutor.h"
#import "TerminalViewController.h"
#import <WebKit/WebKit.h>

// Three views over one Linux runtime:
//   酒馆  the SillyTavern page (WKWebView on 127.0.0.1:8000)
//   日志  server output (requests to the model API are logged there at DEBUG level)
//         plus the page's console, including extension iframes such as Tavern Helper
//   终端  an interactive shell in the same Linux system (LinPad's terminal)

typedef NS_ENUM(NSInteger, STTab) { STTabTavern, STTabLog, STTabTerminal };
typedef NS_ENUM(NSInteger, STLogSource) { STLogSourceApp, STLogSourceServer, STLogSourceWeb };
typedef NS_ENUM(NSInteger, STLogFilter) { STLogFilterAll, STLogFilterServer, STLogFilterWeb, STLogFilterErrors };

static NSString *const STServerURL = @"http://127.0.0.1:8000/";
static const NSUInteger STMaxEntries = 6000;
static const NSUInteger STMaxLineLength = 8000;

@interface STLogEntry : NSObject
@property (nonatomic) STLogSource source;
@property (nonatomic) BOOL error;
@property (nonatomic, copy) NSString *time;
@property (nonatomic, copy) NSString *text;
@end
@implementation STLogEntry
@end

/// WKUserContentController retains its handlers; this breaks the cycle with the controller.
@interface STWeakScriptHandler : NSObject <WKScriptMessageHandler>
@property (nonatomic, weak) id<WKScriptMessageHandler> target;
@end
@implementation STWeakScriptHandler
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    [self.target userContentController:controller didReceiveScriptMessage:message];
}
@end

@interface SillyTavernViewController () <WKScriptMessageHandler, UITextViewDelegate>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UIView *logContainer;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UISegmentedControl *logFilterControl;
@property (nonatomic, strong) UIView *terminalContainer;
@property (nonatomic, strong) UILabel *terminalPlaceholder;
@property (nonatomic, strong) TerminalViewController *terminal;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UISegmentedControl *tabControl;
@property (nonatomic, strong) NSMutableArray<STLogEntry *> *entries;
@property (nonatomic, strong) NSDateFormatter *timeFormatter;
@property (nonatomic, strong) NSRegularExpression *ansiPattern;
@property (nonatomic, strong) NSTimer *probeTimer;
@property (nonatomic, strong) NSURLSession *probeSession;
@property (nonatomic) STTab tab;
@property (nonatomic) STLogFilter logFilter;
@property (nonatomic) BOOL captureWebConsole;
@property (nonatomic) BOOL started;
@property (nonatomic) BOOL checking;
@property (nonatomic) BOOL pageLoaded;
@property (nonatomic) BOOL restartRequested;
@end

@implementation SillyTavernViewController

#pragma mark - Setup

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.entries = [NSMutableArray new];
    self.timeFormatter = [NSDateFormatter new];
    self.timeFormatter.dateFormat = @"HH:mm:ss";
    self.ansiPattern = [NSRegularExpression regularExpressionWithPattern:@"\\x1B\\[([0-9;?]*)([A-Za-z])" options:0 error:nil];
    self.captureWebConsole = YES;

    self.webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:[self webConfiguration]];
    self.webView.hidden = YES;
    if (@available(iOS 16.4, *)) self.webView.inspectable = YES;  // Safari › Develop on a Mac

    self.statusLabel = [UILabel new];
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.text = @"正在启动 Linux…";

    [self buildLogView];
    [self buildTerminalContainer];

    UIView *tavern = [UIView new];
    for (UIView *view in @[self.webView, self.statusLabel]) [self pin:view in:tavern];
    for (UIView *view in @[tavern, self.logContainer, self.terminalContainer]) [self pin:view in:self.view safeArea:YES];
    tavern.tag = STTabTavern;
    self.logContainer.tag = STTabLog;
    self.terminalContainer.tag = STTabTerminal;

    self.tabControl = [[UISegmentedControl alloc] initWithItems:@[@"酒馆", @"日志", @"终端"]];
    self.tabControl.selectedSegmentIndex = STTabTavern;
    [self.tabControl addTarget:self action:@selector(tabChanged) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.tabControl;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"JIT" style:UIBarButtonItemStylePlain
                                                                         target:self action:@selector(enableJIT)];
    [self updateBarItems];
    [self showTab:STTabTavern];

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
            [self attachTerminalIfNeeded];
        } else if (phase == ISHBootPhaseFailed) {
            NSString *message = [AppDelegate bootFailureMessage] ?: @"Linux 启动失败。";
            self.statusLabel.text = message;
            [self log:message source:STLogSourceApp error:YES];
        } else {
            self.statusLabel.text = [NSString stringWithFormat:@"%@\n%@", title ?: @"正在启动 Linux…", detail ?: @""];
        }
    }];
}

- (void)pin:(UIView *)view in:(UIView *)container { [self pin:view in:container safeArea:NO]; }

- (void)pin:(UIView *)view in:(UIView *)container safeArea:(BOOL)safeArea {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:view];
    UILayoutGuide *guide = safeArea ? container.safeAreaLayoutGuide : nil;
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:guide ? guide.leadingAnchor : container.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:guide ? guide.trailingAnchor : container.trailingAnchor],
        [view.topAnchor constraintEqualToAnchor:guide ? guide.topAnchor : container.topAnchor],
        [view.bottomAnchor constraintEqualToAnchor:guide ? guide.bottomAnchor : container.bottomAnchor],
    ]];
}

- (WKWebViewConfiguration *)webConfiguration {
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    configuration.allowsInlineMediaPlayback = YES;
    configuration.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    // Forward console output from the page and every same-origin iframe (Tavern Helper
    // runs character scripts in iframes) to the log, keeping the original console intact.
    NSString *bridge = @"(function(){"
        "if (window.__linpadConsole) return; window.__linpadConsole = true;"
        "var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.linpadConsole;"
        "if (!h) return;"
        "var where = window === window.top ? '' : '[iframe' + (window.name ? ' ' + window.name : '') + '] ';"
        "function text(v){ if (typeof v === 'string') return v;"
        "  if (v instanceof Error) return (v.stack || (v.name + ': ' + v.message));"
        "  try { var s = JSON.stringify(v, function(k, x){ return typeof x === 'bigint' ? String(x) : x; }); return s === undefined ? String(v) : s; }"
        "  catch (e) { return String(v); } }"
        "function send(level, args){ try { var parts = []; for (var i = 0; i < args.length; i++) parts.push(text(args[i]));"
        "  h.postMessage({level: level, text: where + parts.join(' ').slice(0, 8000)}); } catch (e) {} }"
        "['log','info','warn','error','debug'].forEach(function(level){ var original = console[level];"
        "  console[level] = function(){ send(level, arguments); return original && original.apply(console, arguments); }; });"
        "window.addEventListener('error', function(e){ send('error', ['Uncaught', e.message, (e.filename || '') + ':' + (e.lineno || '')]); });"
        "window.addEventListener('unhandledrejection', function(e){ send('error', ['Unhandled rejection', e.reason]); });"
        "})();";
    WKUserScript *script = [[WKUserScript alloc] initWithSource:bridge
                                                 injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                              forMainFrameOnly:NO];
    [configuration.userContentController addUserScript:script];
    STWeakScriptHandler *handler = [STWeakScriptHandler new];
    handler.target = self;
    [configuration.userContentController addScriptMessageHandler:handler name:@"linpadConsole"];
    return configuration;
}

- (void)buildLogView {
    self.logContainer = [UIView new];
    self.logFilterControl = [[UISegmentedControl alloc] initWithItems:@[@"全部", @"服务端", @"网页", @"错误"]];
    self.logFilterControl.selectedSegmentIndex = STLogFilterAll;
    [self.logFilterControl addTarget:self action:@selector(logFilterChanged) forControlEvents:UIControlEventValueChanged];

    self.logView = [UITextView new];
    self.logView.editable = NO;
    self.logView.delegate = self;
    self.logView.alwaysBounceVertical = YES;
    self.logView.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.logView.textContainerInset = UIEdgeInsetsMake(8, 6, 8, 6);
    self.logView.dataDetectorTypes = UIDataDetectorTypeNone;
    if (@available(iOS 16.0, *)) self.logView.findInteractionEnabled = YES;

    for (UIView *view in @[self.logFilterControl, self.logView]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.logContainer addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [self.logFilterControl.topAnchor constraintEqualToAnchor:self.logContainer.topAnchor constant:8],
        [self.logFilterControl.leadingAnchor constraintEqualToAnchor:self.logContainer.leadingAnchor constant:12],
        [self.logFilterControl.trailingAnchor constraintEqualToAnchor:self.logContainer.trailingAnchor constant:-12],
        [self.logView.topAnchor constraintEqualToAnchor:self.logFilterControl.bottomAnchor constant:8],
        [self.logView.leadingAnchor constraintEqualToAnchor:self.logContainer.leadingAnchor],
        [self.logView.trailingAnchor constraintEqualToAnchor:self.logContainer.trailingAnchor],
        [self.logView.bottomAnchor constraintEqualToAnchor:self.logContainer.bottomAnchor],
    ]];
}

- (void)buildTerminalContainer {
    self.terminalContainer = [UIView new];
    self.terminalContainer.backgroundColor = UIColor.blackColor;
    self.terminalPlaceholder = [UILabel new];
    self.terminalPlaceholder.text = @"Linux 启动完成后可以使用终端。";
    self.terminalPlaceholder.textColor = UIColor.lightGrayColor;
    self.terminalPlaceholder.textAlignment = NSTextAlignmentCenter;
    [self pin:self.terminalPlaceholder in:self.terminalContainer];
}

#pragma mark - Tabs

- (void)tabChanged { [self showTab:self.tabControl.selectedSegmentIndex]; }

- (void)showTab:(STTab)tab {
    if (self.tab == STTabTerminal && tab != STTabTerminal) [self.view endEditing:YES];
    self.tab = tab;
    for (UIView *view in @[self.webView.superview, self.logContainer, self.terminalContainer])
        view.hidden = view.tag != tab;
    if (tab == STTabLog) {
        [self renderLog];
        [self scrollLogToBottom];
    } else if (tab == STTabTerminal) {
        [self attachTerminalIfNeeded];
    }
    [self updateBarItems];
}

- (void)updateBarItems {
    UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                              target:self action:@selector(retry)];
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray new];
    if (@available(iOS 16.0, *)) {
        [actions addObject:[UIAction actionWithTitle:@"搜索日志" image:[UIImage systemImageNamed:@"magnifyingglass"]
                                          identifier:nil handler:^(UIAction *a) { [weakSelf findInLog]; }]];
    }
    [actions addObjectsFromArray:@[
        [UIAction actionWithTitle:@"分享日志" image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                       identifier:nil handler:^(UIAction *a) { [weakSelf shareLog]; }],
        [UIAction actionWithTitle:@"拷贝日志" image:[UIImage systemImageNamed:@"doc.on.doc"]
                       identifier:nil handler:^(UIAction *a) { UIPasteboard.generalPasteboard.string = [weakSelf plainLog]; }],
        [UIAction actionWithTitle:@"清空日志" image:[UIImage systemImageNamed:@"trash"]
                       identifier:nil handler:^(UIAction *a) { [weakSelf clearLog]; }],
    ]];
    UIAction *capture = [UIAction actionWithTitle:@"记录网页控制台" image:[UIImage systemImageNamed:@"globe"]
                                       identifier:nil handler:^(UIAction *a) {
        weakSelf.captureWebConsole = !weakSelf.captureWebConsole;
        [weakSelf updateBarItems];
    }];
    capture.state = self.captureWebConsole ? UIMenuElementStateOn : UIMenuElementStateOff;
    UIAction *restart = [UIAction actionWithTitle:@"重启酒馆服务" image:[UIImage systemImageNamed:@"arrow.clockwise.circle"]
                                       identifier:nil handler:^(UIAction *a) { [weakSelf restartServer]; }];
    restart.attributes = UIMenuElementAttributesDestructive;
    UIMenu *menu = [UIMenu menuWithChildren:@[
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:actions],
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[capture, restart]],
    ]];
    UIBarButtonItem *more = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"] menu:menu];
    self.navigationItem.rightBarButtonItems = @[more, refresh];
}

#pragma mark - Terminal

- (void)attachTerminalIfNeeded {
    if (self.terminal || [AppDelegate bootPhase] != ISHBootPhaseRunning) return;
    if (self.tab != STTabTerminal) return;  // start the shell only when it is first shown
    UIStoryboard *storyboard = [UIStoryboard storyboardWithName:@"Terminal" bundle:nil];
    TerminalViewController *terminal = [storyboard instantiateInitialViewController];
    if (![terminal isKindOfClass:TerminalViewController.class]) {
        self.terminalPlaceholder.text = @"无法加载终端。";
        return;
    }
    // Embedded: a shell that exits is replaced by a new one, as in a desktop window.
    terminal.embedded = YES;
    self.terminal = terminal;
    [self addChildViewController:terminal];
    [self pin:terminal.view in:self.terminalContainer];
    [terminal didMoveToParentViewController:self];
    [terminal startNewSession];
}

#pragma mark - Log

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (!self.captureWebConsole || ![message.body isKindOfClass:NSDictionary.class]) return;
    NSString *level = message.body[@"level"];
    NSString *text = message.body[@"text"];
    if (![text isKindOfClass:NSString.class]) return;
    BOOL error = [level isEqual:@"error"] || [level isEqual:@"warn"];
    NSString *tag = [level isKindOfClass:NSString.class] && ![level isEqual:@"log"] ? [NSString stringWithFormat:@"%@: ", level] : @"";
    [self log:[tag stringByAppendingString:text] source:STLogSourceWeb error:error];
}

- (void)log:(NSString *)line source:(STLogSource)source error:(BOOL)error {
    if (line.length > STMaxLineLength)
        line = [[line substringToIndex:STMaxLineLength] stringByAppendingString:@" …(truncated)"];
    STLogEntry *entry = [STLogEntry new];
    entry.source = source;
    entry.error = error;
    entry.time = [self.timeFormatter stringFromDate:NSDate.date];
    entry.text = line;
    [self.entries addObject:entry];
    BOOL trimmed = self.entries.count > STMaxEntries;
    if (trimmed) [self.entries removeObjectsInRange:NSMakeRange(0, self.entries.count - STMaxEntries * 3 / 4)];
    if (self.tab != STTabLog) return;  // rendered when the tab is shown
    if (trimmed) {
        [self renderLog];
    } else if ([self entryPassesFilter:entry]) {
        BOOL follow = [self logIsAtBottom];
        [self.logView.textStorage appendAttributedString:[self render:entry]];
        if (follow) [self scrollLogToBottom];
    }
}

- (BOOL)entryPassesFilter:(STLogEntry *)entry {
    switch (self.logFilter) {
        case STLogFilterAll: return YES;
        case STLogFilterServer: return entry.source != STLogSourceWeb;
        case STLogFilterWeb: return entry.source == STLogSourceWeb;
        case STLogFilterErrors: return entry.error;
    }
    return YES;
}

- (void)logFilterChanged {
    self.logFilter = self.logFilterControl.selectedSegmentIndex;
    [self renderLog];
    [self scrollLogToBottom];
}

- (void)renderLog {
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    for (STLogEntry *entry in self.entries)
        if ([self entryPassesFilter:entry]) [text appendAttributedString:[self render:entry]];
    [self.logView.textStorage setAttributedString:text];
}

- (NSAttributedString *)render:(STLogEntry *)entry {
    UIFont *font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    UIFont *bold = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold];
    UIColor *base = entry.error ? UIColor.systemRedColor : UIColor.labelColor;
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    NSString *badge = entry.source == STLogSourceWeb ? @"网页" : entry.source == STLogSourceServer ? @"服务" : @"应用";
    UIColor *badgeColor = entry.source == STLogSourceWeb ? UIColor.systemTealColor :
                          entry.source == STLogSourceServer ? UIColor.systemIndigoColor : UIColor.systemOrangeColor;
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@ ", entry.time]
        attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.tertiaryLabelColor}]];
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@ ", badge]
        attributes:@{NSFontAttributeName: bold, NSForegroundColorAttributeName: badgeColor}]];

    // Server output uses ANSI colors (SGR); show them, drop other control sequences.
    NSString *line = entry.text;
    __block NSUInteger cursor = 0;
    __block UIColor *color = base;
    __block BOOL strong = NO;
    void (^emit)(NSRange) = ^(NSRange range) {
        if (range.length == 0) return;
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:[line substringWithRange:range]
            attributes:@{NSFontAttributeName: strong ? bold : font, NSForegroundColorAttributeName: color}]];
    };
    [self.ansiPattern enumerateMatchesInString:line options:0 range:NSMakeRange(0, line.length)
                                    usingBlock:^(NSTextCheckingResult *match, NSMatchingFlags flags, BOOL *stop) {
        emit(NSMakeRange(cursor, match.range.location - cursor));
        cursor = NSMaxRange(match.range);
        if (![[line substringWithRange:[match rangeAtIndex:2]] isEqualToString:@"m"]) return;
        NSString *params = [line substringWithRange:[match rangeAtIndex:1]];
        for (NSString *part in [params componentsSeparatedByString:@";"]) {
            NSInteger code = part.length ? part.integerValue : 0;
            if (code == 0) { color = base; strong = NO; }
            else if (code == 1) strong = YES;
            else if (code == 22) strong = NO;
            else if (code == 39) color = base;
            else if ((code >= 30 && code <= 37) || (code >= 90 && code <= 97)) color = [self ansiColor:code % 10 bright:code >= 90 base:base];
        }
    }];
    emit(NSMakeRange(cursor, line.length - cursor));
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{NSFontAttributeName: font}]];
    return out;
}

- (UIColor *)ansiColor:(NSInteger)index bright:(BOOL)bright base:(UIColor *)base {
    switch (index) {
        case 1: return UIColor.systemRedColor;
        case 2: return UIColor.systemGreenColor;
        case 3: return UIColor.systemOrangeColor;
        case 4: return UIColor.systemBlueColor;
        case 5: return UIColor.systemPurpleColor;
        case 6: return UIColor.systemTealColor;
        case 0: return bright ? UIColor.secondaryLabelColor : base;
        default: return base;
    }
}

- (BOOL)logIsAtBottom {
    UIScrollView *scroll = self.logView;
    return scroll.contentOffset.y + scroll.bounds.size.height >= scroll.contentSize.height - 40;
}

- (void)scrollLogToBottom {
    NSUInteger length = self.logView.textStorage.length;
    if (length) [self.logView scrollRangeToVisible:NSMakeRange(length - 1, 1)];
}

- (NSString *)plainLog {
    NSMutableString *text = [NSMutableString new];
    NSRegularExpression *ansi = self.ansiPattern;
    for (STLogEntry *entry in self.entries) {
        if (![self entryPassesFilter:entry]) continue;
        NSString *line = [ansi stringByReplacingMatchesInString:entry.text options:0
                                                          range:NSMakeRange(0, entry.text.length) withTemplate:@""];
        NSString *source = entry.source == STLogSourceWeb ? @"web" : entry.source == STLogSourceServer ? @"server" : @"app";
        [text appendFormat:@"%@ [%@]%@ %@\n", entry.time, source, entry.error ? @" !" : @"", line];
    }
    return text;
}

- (void)findInLog {
    if (self.tab != STTabLog) {
        self.tabControl.selectedSegmentIndex = STTabLog;
        [self showTab:STTabLog];
    }
    if (@available(iOS 16.0, *)) [self.logView.findInteraction presentFindNavigatorShowingReplace:NO];
}

- (void)shareLog {
    NSString *name = [NSString stringWithFormat:@"sillytavern-%@.log",
                      [[self.timeFormatter stringFromDate:NSDate.date] stringByReplacingOccurrencesOfString:@":" withString:@""]];
    NSURL *file = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:name];
    [[self plainLog] writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    share.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItems.firstObject;
    [self presentViewController:share animated:YES completion:nil];
}

- (void)clearLog {
    [self.entries removeAllObjects];
    [self renderLog];
}

#pragma mark - Server

- (void)startServer {
    if (self.started) return;
    self.started = YES;
    self.pageLoaded = NO;
    self.statusLabel.hidden = NO;
    self.statusLabel.text = @"正在启动酒馆…\n可在「日志」中查看进度。";
    [self log:@"启动 /usr/local/bin/linpad-sillytavern" source:STLogSourceApp error:NO];
    __weak typeof(self) weakSelf = self;
    // Keep the shell alive as a parent: the ARM64 JIT has an immediate-exec caveat
    // documented in ISHLinuxHost.spawn. The guest launcher also runs Node as a child.
    int pid = [ISHShellExecutor executeCommand:@"/usr/local/bin/linpad-sillytavern\nexit $?"
        lineCallback:^(NSString *line, BOOL isStdErr) { [weakSelf log:line source:STLogSourceServer error:isStdErr]; }
        completion:^(ISHShellExecutionResult *result) {
            SillyTavernViewController *self = weakSelf;
            if (!self) return;
            [self.probeTimer invalidate];
            self.probeTimer = nil;
            self.started = NO;
            self.pageLoaded = NO;
            self.webView.hidden = YES;
            self.statusLabel.hidden = NO;
            self.statusLabel.text = @"酒馆服务已停止。查看「日志」了解原因，或点刷新重试。";
            [self log:[NSString stringWithFormat:@"服务进程已退出，wait status %d", result.exitCode]
               source:STLogSourceApp error:result.exitCode != 0 && !self.restartRequested];
            if (self.restartRequested) {
                self.restartRequested = NO;
                [self startServer];
            }
        }];
    if (pid < 0) {
        self.started = NO;
        self.statusLabel.text = @"无法启动 Linux shell，查看「日志」。";
        [self log:[NSString stringWithFormat:@"Shell start error: %d", pid] source:STLogSourceApp error:YES];
        return;
    }
    self.probeTimer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        [weakSelf probeServer];
    }];
    [self probeServer];
}

- (void)restartServer {
    if (!self.started) {
        [self retry];
        return;
    }
    self.restartRequested = YES;
    [self log:@"正在重启酒馆服务…" source:STLogSourceApp error:NO];
    // The server is a grandchild of the executor's shell: stop it by name; the launcher
    // then exits and the completion handler starts a fresh one.
    [ISHShellExecutor executeCommand:@"pkill -INT -f 'node [s]erver.js' || true" lineCallback:nil completion:nil];
}

- (void)probeServer {
    if (self.checking || !self.started || self.pageLoaded) return;
    self.checking = YES;
    __weak typeof(self) weakSelf = self;
    NSURL *url = [NSURL URLWithString:STServerURL];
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
            [self log:@"酒馆已就绪：http://127.0.0.1:8000/" source:STLogSourceApp error:NO];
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

- (void)dealloc {
    [self.probeTimer invalidate];
    [self.probeSession invalidateAndCancel];
    [self.webView.configuration.userContentController removeScriptMessageHandlerForName:@"linpadConsole"];
}
@end

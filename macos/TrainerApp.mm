// Native single-player trainer front end. Build with:
// clang++ -std=c++17 -fobjc-arc TrainerApp.mm -framework Cocoa -framework Foundation -framework QuartzCore -framework Carbon -o Trainer
// The game-side bridge owns all game operations. This app only exchanges JSON files.

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <Carbon/Carbon.h>
#include <chrono>
#include <cmath>
#include <memory>
#include <optional>
#include <string>
#include <cerrno>
#include <cstring>
#include <cstdlib>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

namespace {
constexpr NSInteger kProtocol = 1;
constexpr double kFreshSeconds = 10.0;
constexpr double kAckSeconds = 8.0;
constexpr OSType kTrainerHotkeySignature = 0x42435452;
int gPreviewExitCode = 0;
NSDictionary *__strong gInstanceLockTestResult = nil;
NSURL *__strong gIPCOverride = nil;
BOOL gStartHidden = NO;

NSString *NormalizeIPCPath(NSString *selected) {
    NSString *path = [[selected stringByExpandingTildeInPath] stringByStandardizingPath];
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *wrapper = [path stringByAppendingPathComponent:@"Contents/SharedSupport/prefix/drive_c"];
    NSString *prefix = [path stringByAppendingPathComponent:@"drive_c"];
    BOOL directory = NO;
    if ([files fileExistsAtPath:wrapper isDirectory:&directory] && directory)
        return [wrapper stringByAppendingPathComponent:@"codex_trainer"];
    if ([files fileExistsAtPath:prefix isDirectory:&directory] && directory)
        return [prefix stringByAppendingPathComponent:@"codex_trainer"];
    if ([path.lastPathComponent isEqualToString:@"drive_c"])
        return [path stringByAppendingPathComponent:@"codex_trainer"];
    return path;
}

NSURL *ConfiguredIPCURL() {
    if (gIPCOverride) return gIPCOverride;
    const char *environment = std::getenv("BACCHUS_TRAINER_IPC_DIR");
    NSString *path = environment ? [NSString stringWithUTF8String:environment] : nil;
    if (!path.length) path = [NSUserDefaults.standardUserDefaults stringForKey:@"TrainerIPCPath"];
    if (!path.length) path = [NSHomeDirectory() stringByAppendingPathComponent:
        @"Applications/Sikarugir/酒鬼女神的酒诡.app/Contents/SharedSupport/prefix/drive_c/codex_trainer"];
    return [NSURL fileURLWithPath:NormalizeIPCPath(path) isDirectory:YES];
}

void UILog(NSString *message) {
    fprintf(stderr, "[TrainerUI] %s\n", message.UTF8String ?: "");
    fflush(stderr);
}

enum class InstanceLockResult { Acquired, AlreadyRunning, Error };

class InstanceLock final {
    int descriptor_ = -1;
public:
    ~InstanceLock() { if (descriptor_ >= 0) close(descriptor_); }
    InstanceLock() = default;
    InstanceLock(const InstanceLock&) = delete;
    InstanceLock& operator=(const InstanceLock&) = delete;
    int descriptor() const { return descriptor_; }

    InstanceLockResult acquire(NSString *directory) {
        NSError *error = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES
                attributes:@{NSFilePosixPermissions:@0700} error:&error]) {
            UILog([@"single-instance directory unavailable: " stringByAppendingString:error.localizedDescription ?: @"unknown error"]);
            return InstanceLockResult::Error;
        }
        struct stat attributes = {};
        if (lstat(directory.fileSystemRepresentation, &attributes) != 0 || !S_ISDIR(attributes.st_mode)
                || chmod(directory.fileSystemRepresentation, 0700) != 0) {
            UILog(@"single-instance directory must be a private application directory");
            return InstanceLockResult::Error;
        }
        NSString *path = [directory stringByAppendingPathComponent:@"instance.lock"];
        descriptor_ = open(path.fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (descriptor_ < 0) {
            UILog([NSString stringWithFormat:@"single-instance lock open failed: %s", std::strerror(errno)]);
            return InstanceLockResult::Error;
        }
        if (fchmod(descriptor_, 0600) == 0 && flock(descriptor_, LOCK_EX | LOCK_NB) == 0)
            return InstanceLockResult::Acquired;
        int failure = errno;
        close(descriptor_);
        descriptor_ = -1;
        if (failure == EWOULDBLOCK || failure == EAGAIN) return InstanceLockResult::AlreadyRunning;
        UILog([NSString stringWithFormat:@"single-instance lock failed: %s", std::strerror(failure)]);
        return InstanceLockResult::Error;
    }
};

NSDictionary *RunInstanceLockSelfTest() {
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *firstDirectory = [root stringByAppendingPathComponent:@"first-instance"];
    NSString *secondDirectory = [root stringByAppendingPathComponent:@"second-instance"];
    BOOL acquired = NO, samePathBlocked = NO, otherPathAcquired = NO, modesPrivate = NO, closeOnExec = NO;
    {
        InstanceLock first;
        acquired = first.acquire(firstDirectory) == InstanceLockResult::Acquired;
        InstanceLock second;
        otherPathAcquired = second.acquire(secondDirectory) == InstanceLockResult::Acquired;
        if (acquired) {
            closeOnExec = (fcntl(first.descriptor(), F_GETFD) & FD_CLOEXEC) != 0;
            struct stat directoryInfo = {}, fileInfo = {};
            modesPrivate = stat(firstDirectory.fileSystemRepresentation, &directoryInfo) == 0
                && fstat(first.descriptor(), &fileInfo) == 0
                && (directoryInfo.st_mode & 0777) == 0700 && (fileInfo.st_mode & 0777) == 0600;
            std::string path = [[firstDirectory stringByAppendingPathComponent:@"instance.lock"] fileSystemRepresentation];
            int inheritedFirst = first.descriptor(), inheritedSecond = second.descriptor();
            pid_t child = fork();
            if (child == 0) {
                // POSIX only after fork; do not initialize AppKit or create UI.
                close(inheritedFirst);
                if (inheritedSecond >= 0) close(inheritedSecond);
                int duplicate = open(path.c_str(), O_RDWR | O_CLOEXEC | O_NOFOLLOW);
                if (duplicate < 0) _exit(2);
                int result = flock(duplicate, LOCK_EX | LOCK_NB);
                int failure = errno;
                close(duplicate);
                _exit(result != 0 && (failure == EWOULDBLOCK || failure == EAGAIN) ? 0 : 3);
            }
            if (child > 0) {
                int status = 0;
                samePathBlocked = waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0;
            }
        }
    }
    [[NSFileManager defaultManager] removeItemAtPath:root error:nil];
    BOOL ok = acquired && samePathBlocked && otherPathAcquired && modesPrivate && closeOnExec;
    UILog([NSString stringWithFormat:@"single-instance isolated process test ok=%d same_path_blocked=%d", ok, samePathBlocked]);
    return @{@"ok":@(ok),@"first_lock_acquired":@(acquired),@"second_process_same_path_blocked":@(samePathBlocked),
        @"second_isolated_path_acquired":@(otherPathAcquired),@"private_modes_0700_0600":@(modesPrivate),
        @"close_on_exec":@(closeOnExec),@"second_process_created_panel":@NO,@"second_process_registered_hotkeys":@NO};
}

bool IsNumber(id value) { return [value isKindOfClass:[NSNumber class]]; }
bool IsString(id value) { return [value isKindOfClass:[NSString class]]; }
NSString *Text(id value) { return IsString(value) ? value : @""; }

struct Reply {
    bool ok = false;
    bool timeout = false;
    NSDictionary *__strong request = nil;
    NSString *__strong message = nil;
};

// File I/O, the single in-flight request, and the monotonic timeout live here.
// No subprocesses, arbitrary code execution, network access, or game-memory access.
class TrainerIPC final {
    NSURL *__strong directory_;
    NSDictionary *__strong pending_ = nil;
    std::string pendingID_;
    std::chrono::steady_clock::time_point sentAt_;

    NSURL *file(NSString *name) const {
        return [directory_ URLByAppendingPathComponent:name isDirectory:NO];
    }

    NSDictionary *readJSON(NSString *name, NSString **reason) const {
        NSError *error = nil;
        NSData *data = [NSData dataWithContentsOfURL:file(name) options:0 error:&error];
        if (!data) {
            if (reason) *reason = error.localizedDescription;
            return nil;
        }
        id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
        if (![object isKindOfClass:[NSDictionary class]]) {
            if (reason) *reason = error ? error.localizedDescription : @"JSON 顶层必须是对象";
            return nil;
        }
        return object;
    }

public:
    explicit TrainerIPC(NSURL *directory = nil) {
        if (directory) {
            directory_ = directory;
            return;
        }
        directory_ = ConfiguredIPCURL();
    }

    bool busy() const { return pending_ != nil; }

    void publishUIStatus(bool registered, NSString *error, bool expanded, bool hidden = false,
            bool f5Registered = false, NSString *f5Error = nil, NSDictionary *windowInfo = nil) const {
        NSMutableDictionary *status = [@{@"hotkey_registered": @(registered),
            @"hotkey_error": error ?: @"", @"expanded": @(expanded),
            @"pid": @(NSProcessInfo.processInfo.processIdentifier),
            @"hidden": @(hidden), @"f6_registered": @(registered), @"f5_registered": @(f5Registered),
            @"hotkeys_registered": @(registered && f5Registered), @"f6_error": error ?: @"", @"f5_error": f5Error ?: @"",
            @"updated_at": @([NSDate date].timeIntervalSince1970)} mutableCopy];
        if (windowInfo) [status addEntriesFromDictionary:windowInfo];
        NSData *data = [NSJSONSerialization dataWithJSONObject:status options:0 error:nil];
        if (!data) return;
        [[NSFileManager defaultManager] createDirectoryAtURL:directory_ withIntermediateDirectories:YES attributes:nil error:nil];
        [data writeToURL:file(@"ui-status.json") options:NSDataWritingAtomic error:nil];
    }

    NSDictionary *state(NSString **reason) const {
        NSError *error = nil;
        NSDictionary *attributes = [[NSFileManager defaultManager]
            attributesOfItemAtPath:file(@"state.json").path error:&error];
        if (!attributes) {
            if (reason) *reason = @"等待游戏连接";
            return nil;
        }
        NSDate *modified = attributes[NSFileModificationDate];
        if (![modified isKindOfClass:[NSDate class]]) {
            if (reason) *reason = @"状态文件没有有效的更新时间";
            return nil;
        }
        NSTimeInterval age = -[modified timeIntervalSinceNow];
        if (age >= kFreshSeconds || age < -2.0) {
            if (reason) *reason = @"游戏连接已中断，等待新的状态";
            return nil;
        }
        NSString *jsonError = nil;
        NSDictionary *value = readJSON(@"state.json", &jsonError);
        if (!value) {
            if (reason) *reason = [@"无法读取游戏状态：" stringByAppendingString:jsonError ?: @"格式错误"];
            return nil;
        }
        if (!IsNumber(value[@"protocol"]) || [value[@"protocol"] integerValue] != kProtocol) {
            if (reason) *reason = @"游戏接口版本不匹配";
            return nil;
        }
        if (!IsNumber(value[@"ready"]) || ![value[@"ready"] boolValue]) {
            if (reason) *reason = Text(value[@"message"]).length ? Text(value[@"message"]) : @"游戏接口尚未就绪";
            return nil;
        }
        if (![value[@"features"] isKindOfClass:[NSDictionary class]]) {
            if (reason) *reason = @"游戏状态缺少可用功能信息";
            return nil;
        }
        return value;
    }

    bool send(NSDictionary *parameters, NSString **reason) {
        if (busy()) {
            if (reason) *reason = @"正在等待上一条操作的确认";
            return false;
        }
        NSMutableDictionary *request = [parameters mutableCopy];
        NSString *identifier = NSUUID.UUID.UUIDString;
        request[@"protocol"] = @(kProtocol);
        request[@"id"] = identifier;
        NSError *error = nil;
        NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:&error];
        if (!data) {
            if (reason) *reason = error.localizedDescription;
            return false;
        }
        if (![[NSFileManager defaultManager] createDirectoryAtURL:directory_
                withIntermediateDirectories:YES attributes:nil error:&error]) {
            if (reason) *reason = error.localizedDescription;
            return false;
        }
        // NSDataWritingAtomic writes a temporary sibling and renames it into place.
        if (![data writeToURL:file(@"request.json") options:NSDataWritingAtomic error:&error]) {
            if (reason) *reason = error.localizedDescription;
            return false;
        }
        pending_ = [request copy];
        pendingID_ = identifier.UTF8String;
        sentAt_ = std::chrono::steady_clock::now();
        return true;
    }

    std::optional<Reply> poll() {
        if (!busy()) return std::nullopt;
        NSDictionary *response = readJSON(@"response.json", nullptr);
        NSString *identifier = Text(response[@"id"]);
        if (identifier.length && pendingID_ == identifier.UTF8String && IsNumber(response[@"ok"])) {
            Reply reply;
            reply.ok = [response[@"ok"] boolValue];
            reply.request = pending_;
            reply.message = Text(response[@"message"]);
            if (!reply.message.length) reply.message = reply.ok ? @"游戏已确认操作" : @"游戏未完成操作";
            pending_ = nil;
            pendingID_.clear();
            return reply;
        }
        double elapsed = std::chrono::duration<double>(std::chrono::steady_clock::now() - sentAt_).count();
        if (elapsed >= kAckSeconds) {
            Reply reply;
            reply.timeout = true;
            reply.request = pending_;
            reply.message = @"操作确认超时，结果未知；请等待游戏状态更新后再操作";
            pending_ = nil;
            pendingID_.clear();
            return reply;
        }
        return std::nullopt;
    }
};

NSTextField *Label(NSString *text, CGFloat size = 13, NSFontWeight weight = NSFontWeightRegular) {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.font = [NSFont systemFontOfSize:size weight:weight];
    label.textColor = [NSColor colorWithWhite:0.90 alpha:1];
    label.selectable = YES;
    return label;
}

NSStackView *Stack(NSUserInterfaceLayoutOrientation orientation, NSArray<NSView *> *views, CGFloat spacing = 8) {
    NSStackView *stack = [NSStackView stackViewWithViews:views];
    stack.orientation = orientation;
    stack.alignment = orientation == NSUserInterfaceLayoutOrientationVertical ? NSLayoutAttributeLeading : NSLayoutAttributeCenterY;
    stack.spacing = spacing;
    stack.detachesHiddenViews = YES;
    return stack;
}

NSTextField *Input(NSString *placeholder, CGFloat width = 116) {
    NSTextField *input = [[NSTextField alloc] initWithFrame:NSZeroRect];
    input.placeholderString = placeholder;
    input.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
    [input.widthAnchor constraintEqualToConstant:width].active = YES;
    return input;
}

bool ReadInteger(NSTextField *input, long long minimum, long long maximum, NSNumber **result) {
    NSString *value = [input.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!value.length) return false;
    NSCharacterSet *nonDigits = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
    if ([value rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return false;
    NSScanner *scanner = [NSScanner scannerWithString:value];
    long long parsed = 0;
    if (![scanner scanLongLong:&parsed] || !scanner.atEnd || parsed < minimum || parsed > maximum) return false;
    *result = @(parsed);
    return true;
}

bool ReadAlcohol(NSTextField *input, NSNumber **result) {
    NSString *value = [input.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!value.length) return false;
    NSScanner *scanner = [NSScanner scannerWithString:value];
    long long parsed = 0;
    if (![scanner scanLongLong:&parsed] || !scanner.atEnd || parsed < -99 || parsed > 99) return false;
    *result = @(parsed);
    return true;
}

bool ReadFiniteNumber(NSTextField *input, NSNumber **result) {
    NSString *value = [input.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!value.length) return false;
    NSScanner *scanner = [NSScanner scannerWithString:value];
    scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    double parsed = 0;
    if (![scanner scanDouble:&parsed] || !scanner.atEnd || !std::isfinite(parsed)) return false;
    *result = @(parsed);
    return true;
}
} // namespace

@interface TrainerDocumentView : NSView
@end
@implementation TrainerDocumentView
- (BOOL)isFlipped { return YES; }
@end

@interface TrainerPanel : NSPanel
@property(nonatomic) BOOL allowsKey;
@end
@implementation TrainerPanel
- (BOOL)canBecomeKeyWindow { return self.allowsKey; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface TrainerGlassView : NSView
@property(nonatomic) CGFloat radius;
@end
@implementation TrainerGlassView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect rect = NSInsetRect(self.bounds, 1, 1);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:self.radius yRadius:self.radius];
    [[NSColor colorWithCalibratedRed:0.035 green:0.052 blue:0.068 alpha:0.94] setFill];
    [path fill];
    [[NSColor colorWithWhite:0.82 alpha:0.40] setStroke];
    path.lineWidth = 1.1;
    [path stroke];
}
@end

@interface TrainerDragView : NSView
@end
@implementation TrainerDragView
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    for (NSView *view = hit; view && view != self; view = view.superview) {
        if ([view isKindOfClass:NSControl.class] && ![view isKindOfClass:NSTextField.class]) return hit;
    }
    return hit ? self : nil;
}
- (void)mouseDown:(NSEvent *)event { [self.window performWindowDragWithEvent:event]; }
@end

@interface TrainerPillView : TrainerGlassView
@property(nonatomic, copy) void (^onClick)(void);
@property(nonatomic) BOOL trackingMouse;
- (void)completeMouseUp:(BOOL)mouseUp dragged:(BOOL)dragged;
@end
@implementation TrainerPillView
- (NSView *)hitTest:(NSPoint)point { return NSPointInRect(point, self.frame) ? self : nil; }
- (void)completeMouseUp:(BOOL)mouseUp dragged:(BOOL)dragged {
    if (!self.trackingMouse) return;
    self.trackingMouse = NO;
    if (mouseUp && !dragged && self.onClick) self.onClick();
}
- (void)mouseDown:(NSEvent *)event {
    self.trackingMouse = YES;
    NSWindow *window = self.window;
    NSPoint original = window.frame.origin;
    NSPoint start = [window convertPointToScreen:event.locationInWindow];
    BOOL dragged = NO;
    while (self.trackingMouse) {
        NSEvent *next = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
            untilDate:NSDate.distantFuture inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (!next || !window.visible) { [self completeMouseUp:NO dragged:dragged]; break; }
        if (next.type == NSEventTypeLeftMouseUp) { [self completeMouseUp:YES dragged:dragged]; break; }
        NSPoint point = [window convertPointToScreen:next.locationInWindow];
        CGFloat dx = point.x - start.x, dy = point.y - start.y;
        if (std::hypot(dx, dy) >= 4) dragged = YES;
        if (dragged) [window setFrameOrigin:NSMakePoint(original.x + dx, original.y + dy)];
    }
}
@end

@interface TrainerDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate> {
    std::unique_ptr<TrainerIPC> _client;
    TrainerPanel *_window;
    TrainerPanel *_pillWindow;
    TrainerGlassView *_expandedRoot;
    NSScrollView *_scrollView;
    NSButton *_allowModify;
    NSTextField *_hotkeyLabel;
    NSStatusItem *_statusItem;
    NSPoint _anchor;
    BOOL _expanded;
    BOOL _hidden;
    BOOL _previewMode;
    BOOL _selfTestMode;
    BOOL _transitioning;
    NSString *_lastTransitionException;
    NSURL *_selfTestDirectory;
    BOOL _updatingFrames;
    EventHotKeyRef _hotkeyRef;
    EventHotKeyRef _hideHotkeyRef;
    EventHandlerRef _hotkeyHandlerRef;
    BOOL _hotkeyRegistered;
    BOOL _hideHotkeyRegistered;
    NSString *_hotkeyError;
    NSString *_hideHotkeyError;
    UInt32 _hotkeyHeldMask;
    UInt32 _hotkeyRepeatLoggedMask;
    NSUInteger _transitionSerial;
    NSArray<NSTextField *> *_pillReadings;
    NSView *_readingsBanner;
    NSArray<NSTextField *> *_expandedReadings;
    NSView *_pillStateDot;
    NSTimer *_timer;
    NSTimer *_ackTimer;
    NSDictionary *_state;
    NSTextField *_connectionLabel;
    NSTextField *_gameMessage;
    NSTextField *_resultLabel;
    NSTextField *_coinsCurrent;
    NSTextField *_coinsValue;
    NSButton *_coinsButton;
    NSTextField *_coinsReason;
    NSPopUpButton *_drinks;
    NSTextField *_alcoholValue;
    NSButton *_alcoholButton;
    NSTextField *_alcoholReason;
    NSPopUpButton *_cards;
    NSTextField *_handCountCurrent;
    NSTextField *_cardCount;
    NSButton *_cardButton;
    NSTextField *_cardsReason;
    NSButton *_cardMax;
    NSButton *_cardBoost;
    NSButton *_cardAlcoholUnlock;
    NSTextField *_cardMaxMessage;
    NSTextField *_cardBoostMessage;
    NSTextField *_cardAlcoholUnlockMessage;
    BOOL _cardMaxConfirmed;
    BOOL _cardBoostConfirmed;
    BOOL _cardAlcoholUnlockConfirmed;
    NSTextField *_playerCurrent;
    NSTextField *_playerValue;
    NSButton *_playerButton;
    NSTextField *_healthReason;
    NSTextField *_playerAlcoholCurrent;
    NSTextField *_opponentAlcoholCurrent;
    NSTextField *_playerAlcoholValue;
    NSTextField *_opponentAlcoholValue;
    NSButton *_playerAlcoholButton;
    NSButton *_opponentAlcoholButton;
    NSTextField *_alcoholMaxReason;
    NSTextField *_handLimitCurrent;
    NSTextField *_handLimitValue;
    NSButton *_handLimitButton;
    NSTextField *_handLimitReason;
    NSPopUpButton *_rules;
    NSTextField *_ruleStatus;
    NSButton *_ruleApplyButton;
    NSButton *_ruleRemoveButton;
    NSButton *_rulesCatalogButton;
    NSPopUpButton *_ruleFields;
    NSTextField *_ruleFieldCurrent;
    NSTextField *_ruleValue;
    NSButton *_ruleValueButton;
    NSString *_ruleFieldKey;
    NSTextField *_glassLabel;
    NSTextField *_glassesReason;
    NSPopUpButton *_levels;
    NSButton *_levelButton;
    NSTextField *_levelReason;
}
@property(nonatomic, copy) NSString *previewDirectory;
@property(nonatomic, copy) NSString *selfTestReportPath;
- (void)togglePanels:(id)sender;
- (void)toggleHidden:(id)sender;
- (void)handleHotkey:(UInt32)identifier pressed:(BOOL)pressed;
@end

static OSStatus TrainerHotkeyHandler(EventHandlerCallRef next, EventRef event, void *context) {
    (void)next;
    EventHotKeyID identifier = {};
    OSStatus result = GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, nullptr,
        sizeof(identifier), nullptr, &identifier);
    if (result == noErr && identifier.signature == kTrainerHotkeySignature && (identifier.id == 1 || identifier.id == 2)) {
        TrainerDelegate *delegate = (__bridge TrainerDelegate *)context;
        UInt32 kind = GetEventKind(event);
        if (kind == kEventHotKeyPressed || kind == kEventHotKeyReleased)
            [delegate handleHotkey:identifier.id pressed:kind == kEventHotKeyPressed];
        return noErr;
    }
    return eventNotHandledErr;
}

@implementation TrainerDelegate

- (NSButton *)button:(NSString *)title action:(SEL)action {
    NSButton *button = [NSButton buttonWithTitle:title target:self action:action];
    button.bezelStyle = NSBezelStyleRounded;
    button.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    return button;
}

- (NSPopUpButton *)popup {
    NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [popup.widthAnchor constraintEqualToConstant:208].active = YES;
    popup.font = [NSFont systemFontOfSize:12];
    return popup;
}

- (NSTextField *)availabilityLabel {
    NSTextField *label = Label(@"等待读取当前游戏状态", 11.5);
    label.maximumNumberOfLines = 2;
    label.textColor = NSColor.secondaryLabelColor;
    return label;
}

- (NSBox *)section:(NSString *)title views:(NSArray<NSView *> *)views {
    NSBox *box = [[NSBox alloc] initWithFrame:NSZeroRect];
    box.title = title;
    box.titleFont = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    box.boxType = NSBoxPrimary;
    box.contentViewMargins = NSMakeSize(12, 10);
    NSStackView *content = Stack(NSUserInterfaceLayoutOrientationVertical, views, 8);
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [box.contentView addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:box.contentView.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor]
    ]];
    for (NSView *view in views) {
        if ([view isKindOfClass:NSTextField.class])
            [view.widthAnchor constraintEqualToAnchor:content.widthAnchor].active = YES;
    }
    return box;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    _previewMode = self.previewDirectory.length > 0;
    _selfTestMode = self.selfTestReportPath.length > 0;
    if (_selfTestMode || _previewMode) {
        _selfTestDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
        _client = std::make_unique<TrainerIPC>(_selfTestDirectory);
    } else _client = std::make_unique<TrainerIPC>();
    UILog([NSString stringWithFormat:@"launched pid=%d preview=%d self_test=%d", NSProcessInfo.processInfo.processIdentifier, _previewMode, _selfTestMode]);
    _window = [[TrainerPanel alloc] initWithContentRect:NSMakeRect(0, 0, 510, 820)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"酒鬼女神 · 单人修改器";
    [self configurePanel:_window acceptsKey:YES];
    _window.delegate = self;
    _expandedRoot = [[TrainerGlassView alloc] initWithFrame:NSMakeRect(0, 0, 510, 820)];
    _expandedRoot.radius = 26;
    _window.contentView = _expandedRoot;
    TrainerDragView *header = [[TrainerDragView alloc] initWithFrame:NSMakeRect(0, 0, 510, 262)];
    header.autoresizingMask = NSViewWidthSizable;
    [_expandedRoot addSubview:header];

    NSTextField *caption = Label(@"外置控制 · 拖动标题移动", 14, NSFontWeightSemibold);
    caption.frame = NSMakeRect(28, 25, 390, 20);
    caption.textColor = [NSColor colorWithCalibratedRed:0.31 green:0.87 blue:0.81 alpha:1];
    caption.selectable = NO;
    [header addSubview:caption];
    NSTextField *title = Label(@"功能控制", 32, NSFontWeightBold);
    title.frame = NSMakeRect(28, 61, 400, 42);
    title.selectable = NO;
    [header addSubview:title];
    NSButton *collapse = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"chevron.left" accessibilityDescription:@"收起控制面板"]
        target:self action:@selector(togglePanels:)];
    collapse.frame = NSMakeRect(451, 29, 32, 32);
    collapse.bordered = NO;
    collapse.contentTintColor = NSColor.whiteColor;
    collapse.wantsLayer = YES;
    collapse.layer.cornerRadius = 16;
    collapse.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.20].CGColor;
    [header addSubview:collapse];

    _connectionLabel = Label(@"等待游戏连接", 14, NSFontWeightSemibold);
    _connectionLabel.frame = NSMakeRect(28, 108, 444, 20);
    _connectionLabel.selectable = NO;
    [header addSubview:_connectionLabel];
    _gameMessage = Label(@"", 11.5);
    _gameMessage.frame = NSMakeRect(28, 134, 444, 32);
    _gameMessage.maximumNumberOfLines = 2;
    _gameMessage.textColor = NSColor.secondaryLabelColor;
    _gameMessage.selectable = NO;
    [header addSubview:_gameMessage];
    _allowModify = [NSButton checkboxWithTitle:@"允许修改 · 仅控制后续操作" target:self action:@selector(toggleModification:)];
    _allowModify.frame = NSMakeRect(28, 170, 430, 22);
    _allowModify.state = NSControlStateValueOn;
    _allowModify.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    [header addSubview:_allowModify];

    // Keep the same live cup values visible above the scrolling controls.
    _readingsBanner = [[NSView alloc] initWithFrame:NSMakeRect(28, 202, 454, 48)];
    _readingsBanner.wantsLayer = YES;
    _readingsBanner.layer.cornerRadius = 12;
    _readingsBanner.layer.backgroundColor = [NSColor colorWithCalibratedRed:0.31 green:0.87 blue:0.81 alpha:0.08].CGColor;
    _readingsBanner.layer.borderWidth = 1;
    _readingsBanner.layer.borderColor = [NSColor colorWithCalibratedRed:0.31 green:0.87 blue:0.81 alpha:0.22].CGColor;
    NSMutableArray<NSTextField *> *expandedReadings = [NSMutableArray array];
    NSArray<NSString *> *cupNames = @[@"左杯", @"中杯", @"右杯"];
    for (NSUInteger index = 0; index < cupNames.count; ++index) {
        NSTextField *reading = Label([cupNames[index] stringByAppendingString:@"：—"], 14, NSFontWeightSemibold);
        reading.font = [NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightSemibold];
        reading.frame = NSMakeRect(12 + index * 145, 14, 140, 20);
        reading.selectable = NO;
        [reading setAccessibilityLabel:[cupNames[index] stringByAppendingString:@"实时酒度"]];
        [_readingsBanner addSubview:reading];
        [expandedReadings addObject:reading];
    }
    _expandedReadings = expandedReadings;
    [header addSubview:_readingsBanner];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(14, 262, 482, 488)];
    _scrollView = scroll;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = NO;
    scroll.autohidesScrollers = YES;
    scroll.scrollerStyle = NSScrollerStyleOverlay;
    scroll.drawsBackground = NO;
    scroll.contentView.drawsBackground = NO;
    scroll.wantsLayer = YES;
    scroll.layer.masksToBounds = YES;
    scroll.contentView.wantsLayer = YES;
    scroll.contentView.layer.masksToBounds = YES;
    [_expandedRoot addSubview:scroll];

    NSView *document = [[TrainerDocumentView alloc] initWithFrame:NSZeroRect];
    document.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.documentView = document;

    _resultLabel = Label(@"操作结果会显示在这里", 11.5);
    _resultLabel.frame = NSMakeRect(28, 761, 454, 31);
    _resultLabel.maximumNumberOfLines = 2;
    _resultLabel.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    _resultLabel.textColor = NSColor.secondaryLabelColor;
    [_expandedRoot addSubview:_resultLabel];
    _hotkeyLabel = Label(@"F5 隐藏 / 恢复 · F6 展开 / 收起 · 媒体键使用 Fn", 10.5);
    _hotkeyLabel.frame = NSMakeRect(28, 797, 454, 16);
    _hotkeyLabel.textColor = NSColor.secondaryLabelColor;
    _hotkeyLabel.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [_expandedRoot addSubview:_hotkeyLabel];

    _coinsCurrent = Label(@"当前鬼币：—");
    _coinsValue = Input(@"0–2147483647", 166);
    _coinsButton = [self button:@"设定鬼币" action:@selector(setCoins:)];
    _coinsReason = [self availabilityLabel];
    NSBox *coinsBox = [self section:@"鬼币设定" views:@[_coinsCurrent,
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_coinsValue, _coinsButton]), _coinsReason]];
    [coinsBox.heightAnchor constraintEqualToConstant:130].active = YES;

    _drinks = [self popup];
    _alcoholValue = Input(@"-99–99", 72);
    _alcoholButton = [self button:@"设定度数" action:@selector(setAlcohol:)];
    _alcoholReason = [self availabilityLabel];
    NSBox *alcoholBox = [self section:@"逐杯调酒" views:@[
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_drinks, _alcoholValue, Label(@"度"), _alcoholButton]), _alcoholReason]];
    [alcoholBox.heightAnchor constraintEqualToConstant:106].active = YES;

    _cards = [self popup];
    _handCountCurrent = Label(@"当前手牌：—");
    _cardCount = Input(@"1–99", 54);
    _cardCount.stringValue = @"1";
    _cardButton = [self button:@"给卡" action:@selector(giveCard:)];
    _cardsReason = [self availabilityLabel];
    NSBox *cardsBox = [self section:@"给卡" views:@[_handCountCurrent,
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_cards, Label(@"数量"), _cardCount, Label(@"张"), _cardButton]), _cardsReason]];
    [cardsBox.heightAnchor constraintEqualToConstant:130].active = YES;

    _cardMax = [NSButton checkboxWithTitle:@"全部卡牌满级" target:self action:@selector(toggleCardMax:)];
    _cardMax.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    _cardMaxMessage = Label(@"等待游戏卡牌升级接口就绪", 11.5);
    _cardMaxMessage.maximumNumberOfLines = 2;
    _cardMaxMessage.textColor = NSColor.secondaryLabelColor;
    NSTextField *maxNote = Label(@"关闭仅停止后续自动升级；已获得等级不会回降。", 10.5);
    maxNote.textColor = NSColor.secondaryLabelColor;
    _cardBoost = [NSButton checkboxWithTitle:@"概率 100% · 错乱之钟女神双杯" target:self action:@selector(toggleCardBoost:)];
    _cardBoost.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    _cardBoostMessage = Label(@"等待概率与女神双杯接口核验", 11.5);
    _cardBoostMessage.maximumNumberOfLines = 2;
    _cardBoostMessage.textColor = NSColor.secondaryLabelColor;
    _cardAlcoholUnlock = [NSButton checkboxWithTitle:@"解除卡牌醉酒度限制" target:self action:@selector(toggleCardAlcoholUnlock:)];
    _cardAlcoholUnlock.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    _cardAlcoholUnlockMessage = [self availabilityLabel];
    NSBox *upgradesBox = [self section:@"卡牌强化" views:@[
        _cardMax, _cardMaxMessage, maxNote, _cardBoost, _cardBoostMessage,
        _cardAlcoholUnlock, _cardAlcoholUnlockMessage]];
    [upgradesBox.heightAnchor constraintEqualToConstant:254].active = YES;

    _handLimitCurrent = Label(@"当前手牌上限：—");
    [_handLimitCurrent.widthAnchor constraintEqualToConstant:164].active = YES;
    _handLimitValue = Input(@"1–1000", 100);
    _handLimitButton = [self button:@"设定上限" action:@selector(setHandLimit:)];
    _handLimitReason = [self availabilityLabel];
    NSBox *handLimitBox = [self section:@"手牌上限" views:@[
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_handLimitCurrent, _handLimitValue, _handLimitButton]), _handLimitReason]];
    [handLimitBox.heightAnchor constraintEqualToConstant:106].active = YES;

    _playerCurrent = Label(@"玩家 LP 上限：—");
    [_playerCurrent.widthAnchor constraintEqualToConstant:164].active = YES;
    _playerValue = Input(@"1–1000000", 100);
    _playerButton = [self button:@"设定生命" action:@selector(setPlayerMax:)];
    _healthReason = [self availabilityLabel];
    NSBox *healthBox = [self section:@"生命 LP（玩家）" views:@[
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_playerCurrent, _playerValue, _playerButton]), _healthReason]];
    [healthBox.heightAnchor constraintEqualToConstant:106].active = YES;

    _playerAlcoholCurrent = Label(@"玩家耐受上限：—");
    _opponentAlcoholCurrent = Label(@"女神耐受上限：—");
    [_playerAlcoholCurrent.widthAnchor constraintEqualToConstant:164].active = YES;
    [_opponentAlcoholCurrent.widthAnchor constraintEqualToConstant:164].active = YES;
    _playerAlcoholValue = Input(@"1–1000000", 100);
    _opponentAlcoholValue = Input(@"1–1000000", 100);
    _playerAlcoholButton = [self button:@"设定玩家" action:@selector(setPlayerAlcoholMax:)];
    _opponentAlcoholButton = [self button:@"设定女神" action:@selector(setOpponentAlcoholMax:)];
    _alcoholMaxReason = [self availabilityLabel];
    NSBox *alcoholMaxBox = [self section:@"双方耐受" views:@[
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_playerAlcoholCurrent, _playerAlcoholValue, _playerAlcoholButton]),
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_opponentAlcoholCurrent, _opponentAlcoholValue, _opponentAlcoholButton]), _alcoholMaxReason]];
    [alcoholMaxBox.heightAnchor constraintEqualToConstant:138].active = YES;

    _rules = [self popup];
    _rules.target = self;
    _rules.action = @selector(ruleSelectionChanged:);
    _ruleApplyButton = [self button:@"添加 / 切换" action:@selector(applyRule:)];
    _ruleRemoveButton = [self button:@"移除规则" action:@selector(removeRule:)];
    _ruleStatus = Label(@"规则接口就绪后可选择");
    _ruleStatus.textColor = NSColor.secondaryLabelColor;
    _ruleFields = [self popup];
    _ruleFields.target = self;
    _ruleFields.action = @selector(ruleFieldSelectionChanged:);
    _ruleValue = Input(@"数值", 80);
    _ruleValueButton = [self button:@"设定数值" action:@selector(setRuleValue:)];
    _ruleFieldCurrent = Label(@"数值接口就绪后显示可编辑字段");
    _ruleFieldCurrent.textColor = NSColor.secondaryLabelColor;
    _rulesCatalogButton = [self button:@"读取全部规则" action:@selector(readRulesCatalog:)];
    NSBox *rulesBox = [self section:@"女神规则" views:@[
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_rules, _ruleApplyButton, _ruleRemoveButton]), _ruleStatus,
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_ruleFields, _ruleValue, _ruleValueButton]), _ruleFieldCurrent,
        _rulesCatalogButton]];
    [rulesBox.heightAnchor constraintEqualToConstant:210].active = YES;

    NSTextField *readingsNote = Label(@"实时读数，不消耗卡牌", 12);
    readingsNote.textColor = NSColor.secondaryLabelColor;
    _glassLabel = Label(@"左杯：—\n中杯：—\n右杯：—");
    _glassLabel.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
    _glassLabel.textColor = NSColor.secondaryLabelColor;
    _glassesReason = [self availabilityLabel];
    NSBox *revealBox = [self section:@"查看三杯" views:@[readingsNote, _glassLabel, _glassesReason]];
    [revealBox.heightAnchor constraintEqualToConstant:160].active = YES;

    _levels = [self popup];
    _levelButton = [self button:@"切换关卡" action:@selector(selectLevel:)];
    _levelReason = [self availabilityLabel];
    NSTextField *levelPreparation = Label(@"切换会重开目标关；存档或切场时排队", 11.5);
    levelPreparation.textColor = NSColor.secondaryLabelColor;
    NSBox *levelBox = [self section:@"随时选关" views:@[
        Stack(NSUserInterfaceLayoutOrientationHorizontal, @[_levels, _levelButton]), levelPreparation, _levelReason]];
    [levelBox.heightAnchor constraintEqualToConstant:130].active = YES;

    NSStackView *root = Stack(NSUserInterfaceLayoutOrientationVertical,
        @[coinsBox, alcoholBox, cardsBox, upgradesBox, handLimitBox,
            healthBox, alcoholMaxBox, rulesBox, revealBox, levelBox], 12);
    root.translatesAutoresizingMaskIntoConstraints = NO;
    [document addSubview:root];
    [NSLayoutConstraint activateConstraints:@[
        [document.widthAnchor constraintEqualToAnchor:scroll.contentView.widthAnchor],
        [root.leadingAnchor constraintEqualToAnchor:document.leadingAnchor constant:14],
        [root.trailingAnchor constraintEqualToAnchor:document.trailingAnchor constant:-14],
        [root.topAnchor constraintEqualToAnchor:document.topAnchor constant:8],
        [root.bottomAnchor constraintEqualToAnchor:document.bottomAnchor constant:-12]
    ]];
    for (NSView *view in root.arrangedSubviews) {
        [view.widthAnchor constraintEqualToAnchor:root.widthAnchor].active = YES;
    }
    [self buildPill];
    [self tick:nil];
    if (_previewMode) {
        gPreviewExitCode = [self renderPreviews:self.previewDirectory] ? 0 : 1;
        [NSFileManager.defaultManager removeItemAtURL:_selfTestDirectory error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
        return;
    }
    if (_selfTestMode) {
        _anchor = NSMakePoint(NSMinX(NSScreen.mainScreen.visibleFrame) + 20, NSMaxY(NSScreen.mainScreen.visibleFrame) - 30);
        [self startUISelfTest];
        return;
    }
    [self buildMenu];
    [self buildStatusMenu];
    [self installHotkey];
    [self loadAnchor];
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.2 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    _ackTimer = [NSTimer scheduledTimerWithTimeInterval:0.05 target:self selector:@selector(pollAcknowledgement:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_ackTimer forMode:NSRunLoopCommonModes];
    BOOL wasExpanded = [NSUserDefaults.standardUserDefaults boolForKey:@"TrainerPanelExplicitStateChosen"]
        && [NSUserDefaults.standardUserDefaults boolForKey:@"TrainerPanelExpanded"];
    if (gStartHidden) {
        _hidden = YES;
        _expanded = NO;
        [self publishUIStatus];
    } else [self setExpanded:wasExpanded activate:NO source:@"startup_saved_user_choice"];
}

- (void)configurePanel:(TrainerPanel *)panel acceptsKey:(BOOL)acceptsKey {
    panel.allowsKey = acceptsKey;
    panel.floatingPanel = YES;
    panel.becomesKeyOnlyIfNeeded = YES;
    // Wine's full-screen windows can sit above the ordinary status-window
    // level. Keep this small overlay above them without activating an app.
    panel.level = NSScreenSaverWindowLevel;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
        | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorCanJoinAllApplications;
    panel.hidesOnDeactivate = NO;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    panel.releasedWhenClosed = NO;
    panel.movableByWindowBackground = NO;
}

- (void)buildPill {
    _pillWindow = [[TrainerPanel alloc] initWithContentRect:NSMakeRect(0, 0, 72, 228)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    [self configurePanel:_pillWindow acceptsKey:NO];
    _pillWindow.delegate = self;
    TrainerPillView *pill = [[TrainerPillView alloc] initWithFrame:NSMakeRect(0, 0, 72, 228)];
    pill.radius = 35;
    __weak TrainerDelegate *weakSelf = self;
    pill.onClick = ^{ [weakSelf togglePanels:@"pill_mouse_up"]; };
    _pillWindow.contentView = pill;
    NSImageView *chevron = [[NSImageView alloc] initWithFrame:NSMakeRect(29, 18, 14, 16)];
    chevron.image = [NSImage imageWithSystemSymbolName:@"chevron.right" accessibilityDescription:@"展开控制面板"];
    chevron.contentTintColor = NSColor.whiteColor;
    [pill addSubview:chevron];
    NSTextField *title = Label(@"控\n制", 17, NSFontWeightBold);
    title.frame = NSMakeRect(16, 48, 40, 46);
    title.alignment = NSTextAlignmentCenter;
    title.selectable = NO;
    [pill addSubview:title];
    NSView *line = [[NSView alloc] initWithFrame:NSMakeRect(21, 104, 30, 1)];
    line.wantsLayer = YES;
    line.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.19].CGColor;
    [pill addSubview:line];
    NSMutableArray *readings = [NSMutableArray array];
    NSArray *slots = @[@"左 —", @"中 —", @"右 —"];
    for (NSUInteger index = 0; index < slots.count; ++index) {
        NSTextField *label = Label(slots[index], 12.5, NSFontWeightSemibold);
        label.font = [NSFont monospacedDigitSystemFontOfSize:12.5 weight:NSFontWeightSemibold];
        label.frame = NSMakeRect(4, 120 + index * 27, 64, 20);
        label.alignment = NSTextAlignmentCenter;
        label.selectable = NO;
        [pill addSubview:label];
        [readings addObject:label];
    }
    _pillReadings = readings;
    _pillStateDot = [[NSView alloc] initWithFrame:NSMakeRect(33.5, 205, 5, 5)];
    _pillStateDot.wantsLayer = YES;
    _pillStateDot.layer.cornerRadius = 2.5;
    _pillStateDot.layer.backgroundColor = NSColor.secondaryLabelColor.CGColor;
    [pill addSubview:_pillStateDot];
}

- (void)buildStatusMenu {
    _statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    _statusItem.button.image = [NSImage imageWithSystemSymbolName:@"slider.horizontal.3" accessibilityDescription:@"酒鬼女神控制面板"];
    _statusItem.button.toolTip = @"酒鬼女神控制面板 · F6 展开 / 收起";
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"控制面板"];
    NSMenuItem *toggle = [menu addItemWithTitle:@"展开 / 收起控制面板" action:@selector(togglePanels:) keyEquivalent:@""];
    toggle.target = self;
    NSMenuItem *hide = [menu addItemWithTitle:@"隐藏 / 恢复控制面板（F5）" action:@selector(toggleHidden:) keyEquivalent:@""];
    hide.target = self;
    NSMenuItem *connection = [menu addItemWithTitle:@"选择游戏连接目录…" action:@selector(chooseIPCFolder:) keyEquivalent:@""];
    connection.target = self;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"退出控制面板" action:@selector(terminate:) keyEquivalent:@"q"];
    _statusItem.menu = menu;
}

- (void)chooseIPCFolder:(id)sender {
    (void)sender;
    if (_client && _client->busy()) {
        [self setResult:@"请等待当前操作返回后再切换游戏连接" error:YES];
        return;
    }
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.allowsMultipleSelection = NO;
    panel.treatsFilePackagesAsDirectories = YES;
    panel.title = @"选择游戏连接目录";
    panel.message = @"选择 Wine 游戏包装器、prefix、drive_c 或其中的 codex_trainer 文件夹。";
    panel.prompt = @"连接";
    [NSApp activateIgnoringOtherApps:YES];
    if ([panel runModal] != NSModalResponseOK || !panel.URL) return;
    NSString *path = NormalizeIPCPath(panel.URL.path);
    gIPCOverride = [NSURL fileURLWithPath:path isDirectory:YES];
    [NSUserDefaults.standardUserDefaults setObject:path forKey:@"TrainerIPCPath"];
    _client = std::make_unique<TrainerIPC>(gIPCOverride);
    _state = nil;
    [self tick:nil];
    [self setResult:@"连接目录已保存，等待游戏状态" error:NO];
}

- (void)installHotkey {
    EventTypeSpec types[] = {{kEventClassKeyboard, kEventHotKeyPressed}, {kEventClassKeyboard, kEventHotKeyReleased}};
    OSStatus status = InstallEventHandler(GetApplicationEventTarget(), TrainerHotkeyHandler, 2, types,
        (__bridge void *)self, &_hotkeyHandlerRef);
    if (status == noErr) {
        EventHotKeyID identifier = {kTrainerHotkeySignature, 1};
        status = RegisterEventHotKey(kVK_F6, 0, identifier, GetApplicationEventTarget(), 0, &_hotkeyRef);
    }
    _hotkeyRegistered = status == noErr;
    _hotkeyError = _hotkeyRegistered ? @"" : [NSString stringWithFormat:@"F6 注册失败（系统状态 %d）", (int)status];
    OSStatus hideStatus = _hotkeyHandlerRef ? noErr : status;
    if (hideStatus == noErr) {
        EventHotKeyID identifier = {kTrainerHotkeySignature, 2};
        hideStatus = RegisterEventHotKey(kVK_F5, 0, identifier, GetApplicationEventTarget(), 0, &_hideHotkeyRef);
    }
    _hideHotkeyRegistered = hideStatus == noErr;
    _hideHotkeyError = _hideHotkeyRegistered ? @"" : [NSString stringWithFormat:@"F5 注册失败（系统状态 %d）", (int)hideStatus];
    if (!_hotkeyRegistered || !_hideHotkeyRegistered)
        _hotkeyLabel.stringValue = [NSString stringWithFormat:@"%@ %@ · 可用菜单栏切换", _hotkeyError, _hideHotkeyError];
    [self publishUIStatus];
}

- (void)publishUIStatus {
    if (!_previewMode && !_selfTestMode && _client) {
        NSWindow *panel = _expanded ? _window : _pillWindow;
        NSDictionary *info = @{@"app_active":@(NSApp.isActive),@"app_hidden":@(NSApp.isHidden),
            @"panel_visible":@(panel.visible),@"panel_on_active_space":@(panel.onActiveSpace),
            @"panel_occlusion_visible":@((panel.occlusionState & NSWindowOcclusionStateVisible) != 0),
            @"panel_key":@(panel.keyWindow),@"panel_level":@(panel.level),
            @"panel_frame":NSStringFromRect(panel.frame),
            @"panel_all_applications":@((panel.collectionBehavior & NSWindowCollectionBehaviorCanJoinAllApplications) != 0)};
        _client->publishUIStatus(_hotkeyRegistered, _hotkeyError, _expanded, _hidden, _hideHotkeyRegistered, _hideHotkeyError, info);
    }
}

- (void)loadAnchor {
    NSScreen *screen = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    NSRect visible = screen.visibleFrame;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults integerForKey:@"TrainerCompactPillPlacementVersion"] < 1) {
        _anchor = NSMakePoint(NSMinX(visible) + 4, NSMaxY(visible) - 8);
        [defaults setInteger:1 forKey:@"TrainerCompactPillPlacementVersion"];
    } else if ([defaults objectForKey:@"TrainerPanelAnchorX"] && [defaults objectForKey:@"TrainerPanelAnchorTop"]) {
        _anchor = NSMakePoint([defaults doubleForKey:@"TrainerPanelAnchorX"], [defaults doubleForKey:@"TrainerPanelAnchorTop"]);
    } else {
        _anchor = NSMakePoint(NSMinX(visible) + 4, NSMaxY(visible) - 8);
    }
    if (!std::isfinite(_anchor.x) || !std::isfinite(_anchor.y)) _anchor = NSMakePoint(NSMinX(visible) + 50, NSMaxY(visible) - 80);
}

- (void)saveAnchor {
    if (_previewMode || _selfTestMode) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setDouble:_anchor.x forKey:@"TrainerPanelAnchorX"];
    [defaults setDouble:_anchor.y forKey:@"TrainerPanelAnchorTop"];
    [defaults setBool:_expanded forKey:@"TrainerPanelExpanded"];
}

- (void)windowDidMove:(NSNotification *)notification {
    if (_updatingFrames || _previewMode || _selfTestMode) return;
    NSWindow *active = _expanded ? _window : _pillWindow;
    if (notification.object != active) return;
    _anchor = NSMakePoint(NSMinX(active.frame), NSMaxY(active.frame));
    [self saveAnchor];
}

- (void)setExpanded:(BOOL)expanded activate:(BOOL)activate {
    [self setExpanded:expanded activate:activate source:_selfTestMode ? @"self_test" : @"action"];
}

- (void)setExpanded:(BOOL)expanded activate:(BOOL)activate source:(NSString *)source {
    if (_transitioning) return;
    _transitioning = YES;
    _transitionSerial++;
    UILog([NSString stringWithFormat:@"transition begin serial=%lu source=%@ expanded=%d activate=%d", (unsigned long)_transitionSerial, source, expanded, activate]);
    @try {
    NSScreen *screen = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    for (NSScreen *candidate in NSScreen.screens) {
        if (NSPointInRect(NSMakePoint(_anchor.x + 1, _anchor.y - 1), candidate.visibleFrame)) { screen = candidate; break; }
    }
    NSRect visible = screen.visibleFrame;
    CGFloat width = expanded ? 510 : 72;
    CGFloat height = expanded ? MIN(820, NSHeight(visible) - 24) : 228;
    _anchor.x = MAX(NSMinX(visible) + 4, MIN(_anchor.x, NSMaxX(visible) - width - 4));
    _anchor.y = MAX(NSMinY(visible) + height + 4, MIN(_anchor.y, NSMaxY(visible) - 4));
    _updatingFrames = YES;
    TrainerPanel *panel = expanded ? _window : _pillWindow;
    [panel setFrame:NSMakeRect(_anchor.x, _anchor.y - height, width, height) display:NO];
    _updatingFrames = NO;
    _expanded = expanded;
    _hidden = NO;
    if (expanded) {
        // This nonactivating panel can borrow keyboard focus without changing
        // the frontmost app. F6 only orders it forward; editable fields request
        // key focus when clicked. Never activate the app or switch Spaces here.
        if (activate) [_window makeKeyAndOrderFront:nil];
        else [_window orderFrontRegardless];
        [_pillWindow orderOut:nil];
    } else {
        [_pillWindow orderFrontRegardless];
        // orderOut handles key-window resignation through AppKit's lifecycle.
        [_window orderOut:nil];
    }
    [self saveAnchor];
    [self publishUIStatus];
    } @catch (NSException *exception) {
        _lastTransitionException = [NSString stringWithFormat:@"%@: %@", exception.name, exception.reason ?: @""];
        UILog([@"transition exception " stringByAppendingString:_lastTransitionException]);
        _expanded = NO;
        [_pillWindow orderFrontRegardless];
        [_window orderOut:nil];
        [self publishUIStatus];
    } @finally {
        _transitioning = NO;
        _updatingFrames = NO;
    }
    UILog([NSString stringWithFormat:@"transition end expanded=%d expanded_visible=%d collapsed_visible=%d", _expanded, _window.visible, _pillWindow.visible]);
}

- (void)startUISelfTest {
    // A separate process exercises only its own windows. No game requests,
    // global hotkey, status item, preference writes, or other-app activation.
    __block NSUInteger step = 0;
    __block NSUInteger transitions = 0;
    __block BOOL inputPassed = NO;
    __block BOOL nativeTextInputPassed = NO;
    __block NSDictionary *nativeInputDetails = @{};
    __block BOOL inputEventPending = NO;
    __block NSUInteger inputWaitTicks = 0;
    __block NSString *inputBeforeText = nil;
    const NSUInteger transitionLimit = std::getenv("PUKEY_UI_TEST_QUICK") ? 4 : 80;
    __block NSUInteger appActivations = 0, spaceChanges = 0;
    BOOL initiallyActive = NSApp.isActive;
    pid_t initialFrontmostPID = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    id activationObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification
        object:NSApp queue:nil usingBlock:^(NSNotification *note) { (void)note; appActivations++; }];
    id spaceObserver = [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification
        object:nil queue:nil usingBlock:^(NSNotification *note) { (void)note; spaceChanges++; }];
    NSMutableArray *failures = [NSMutableArray array];
    if (![gInstanceLockTestResult[@"ok"] boolValue]) [failures addObject:@"single-instance isolated process test failed"];
    NSFileManager *files = NSFileManager.defaultManager;
    [files createDirectoryAtURL:_selfTestDirectory withIntermediateDirectories:YES attributes:nil error:nil];
    void (^writeTestJSON)(NSString *, NSDictionary *) = ^(NSString *name, NSDictionary *value) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
        if (![data writeToURL:[self->_selfTestDirectory URLByAppendingPathComponent:name] options:NSDataWritingAtomic error:nil])
            [failures addObject:@"could not write isolated UI fixture"];
    };
    NSDictionary *validFixture = @{@"protocol":@1,@"ready":@YES,
        @"features":@{@"coins":@YES,@"alcohol":@YES,@"cards":@YES,@"hand_limit":@YES,
            @"rules":@YES,@"rule_values":@YES,@"rules_catalog":@YES,@"card_alcohol_unlock":@YES},
        @"card_alcohol_unlock_enabled":@NO,@"card_alcohol_unlock_message":@"隔离测试：卡牌醉酒度接口已就绪",
        @"rule_capabilities":@{@"add":@YES,@"remove":@YES,@"values":@YES},
        @"coins":@99,@"hand_count":@7,@"hand_limit":@20,
        @"drinks":@[@{@"id":@"left",@"name":@"测试酒 A"},@{@"id":@"center",@"name":@"测试酒 B"},@{@"id":@"right",@"name":@"测试酒 C"}],
        @"cards":@[@{@"id":@"test/card_a",@"name":@"隔离测试卡 A"},@{@"id":@"test/card_b",@"name":@"隔离测试卡 B"}],
        @"rules":@[@{@"id":@"test/rule_a",@"name":@"隔离测试规则 A",@"enabled":@YES,
            @"fields":@[@{@"id":@"chance",@"name":@"概率",@"value":@0.25},@{@"id":@"power",@"name":@"强度",@"value":@2}]},
            @{@"id":@"test/rule_b",@"name":@"隔离测试规则 B",@"enabled":@NO,@"fields":@[]}],
        @"glasses":@[@{@"slot":@"left",@"effective_alcohol":@(-99)},@{@"slot":@"center",@"effective_alcohol":@(-5)},@{@"slot":@"right",@"effective_alcohol":@99}]};
    writeTestJSON(@"state.json", validFixture);
    [self tick:nil];
    BOOL validStatePassed = _alcoholButton.enabled && _cardButton.enabled && _drinks.numberOfItems == 3
        && _cards.numberOfItems == 2 && [_handCountCurrent.stringValue containsString:@"7 张"];
    [_drinks selectItemAtIndex:1];
    _alcoholValue.stringValue = @"-5";
    [self setAlcohol:nil]; // Writes only to this test's isolated UUID directory.
    NSData *requestData = [NSData dataWithContentsOfURL:[_selfTestDirectory URLByAppendingPathComponent:@"request.json"]];
    NSDictionary *request = requestData ? [NSJSONSerialization JSONObjectWithData:requestData options:0 error:nil] : nil;
    BOOL slotRequestPassed = [request[@"action"] isEqual:@"alcohol"] && [request[@"drink_id"] isEqual:@"center"]
        && [request[@"value"] longLongValue] == -5;
    if (request[@"id"]) writeTestJSON(@"response.json", @{@"id":request[@"id"],@"ok":@YES,@"message":@"隔离 UI 测试确认"});
    [self tick:nil];
    BOOL rangeRejectionPassed = YES;
    for (NSString *invalid in @[@"-100",@"100",@"1.5"]) {
        _alcoholValue.stringValue = invalid;
        [self setAlcohol:nil];
        NSData *after = [NSData dataWithContentsOfURL:[_selfTestDirectory URLByAppendingPathComponent:@"request.json"]];
        rangeRejectionPassed = rangeRejectionPassed && [requestData isEqualToData:after] && !_client->busy();
    }
    _alcoholValue.stringValue = @"-5";
    NSString *negative = @"左 -99°";
    BOOL negativeReadingFit = [_pillReadings[0].stringValue isEqualToString:negative]
        && [negative sizeWithAttributes:@{NSFontAttributeName:_pillReadings[0].font}].width <= NSWidth(_pillReadings[0].bounds);
    BOOL bannerInitialPassed = [[_expandedReadings valueForKey:@"stringValue"]
        isEqualToArray:@[@"左杯：-99°", @"中杯：-5°", @"右杯：99°"]];
    BOOL bannerTextFitPassed = YES;
    for (NSTextField *reading in _expandedReadings) {
        bannerTextFitPassed = bannerTextFitPassed
            && [reading.stringValue sizeWithAttributes:@{NSFontAttributeName:reading.font}].width <= NSWidth(reading.bounds);
    }
    [_expandedRoot layoutSubtreeIfNeeded];
    [_scrollView.documentView layoutSubtreeIfNeeded];
    NSRect bannerRect = [_readingsBanner convertRect:_readingsBanner.bounds toView:_expandedRoot];
    NSRect allowRect = [_allowModify convertRect:_allowModify.bounds toView:_expandedRoot];
    NSPoint scrollOrigin = _scrollView.contentView.bounds.origin;
    [_scrollView.contentView scrollToPoint:NSMakePoint(0, MAX(0, NSHeight(_scrollView.documentView.bounds) - NSHeight(_scrollView.contentView.bounds)))];
    [_scrollView reflectScrolledClipView:_scrollView.contentView];
    BOOL bannerFixedHeaderPassed = ![_readingsBanner isDescendantOf:_scrollView]
        && NSMinY(bannerRect) >= NSMaxY(allowRect) && NSMaxY(bannerRect) <= NSMinY(_scrollView.frame)
        && NSContainsRect(_expandedRoot.bounds, bannerRect)
        && NSEqualRects(bannerRect, [_readingsBanner convertRect:_readingsBanner.bounds toView:_expandedRoot])
        && _scrollView.contentView.bounds.origin.y > scrollOrigin.y;
    [_scrollView.contentView scrollToPoint:scrollOrigin];
    [_scrollView reflectScrolledClipView:_scrollView.contentView];
    NSMutableDictionary *changedGlasses = [validFixture mutableCopy];
    changedGlasses[@"glasses"] = @[@{@"slot":@"left",@"alcohol":@4,@"effective_alcohol":@5},
        @{@"slot":@"center",@"alcohol":@(-7)}];
    _allowModify.state = NSControlStateValueOff;
    [self toggleModification:nil];
    writeTestJSON(@"state.json", changedGlasses);
    [self tick:nil];
    BOOL bannerUpdatePassed = [[_expandedReadings valueForKey:@"stringValue"]
        isEqualToArray:@[@"左杯：5°", @"中杯：-7°", @"右杯：—"]]
        && [[_pillReadings valueForKey:@"stringValue"] isEqualToArray:@[@"左 5°", @"中 -7°", @"右 —"]]
        && !_alcoholButton.enabled;
    _allowModify.state = NSControlStateValueOn;
    writeTestJSON(@"state.json", validFixture);
    [self tick:nil];
    [_ruleFields selectItemAtIndex:1];
    [self ruleFieldSelectionChanged:nil];
    id selectedRule = _rules.selectedItem.representedObject;
    id selectedField = _ruleFields.selectedItem.representedObject;
    NSString *selectedValue = _ruleValue.stringValue;
    [self readRulesCatalog:nil];
    NSData *catalogData = [NSData dataWithContentsOfURL:[_selfTestDirectory URLByAppendingPathComponent:@"request.json"]];
    NSDictionary *catalogRequest = catalogData ? [NSJSONSerialization JSONObjectWithData:catalogData options:0 error:nil] : nil;
    BOOL catalogActionPassed = [catalogRequest[@"action"] isEqual:@"rules_catalog"] && catalogRequest.count == 3;
    NSMutableDictionary *catalogFixture = [validFixture mutableCopy];
    NSMutableArray *catalogRules = [validFixture[@"rules"] mutableCopy];
    [catalogRules insertObject:@{@"id":@"test/rule_new",@"name":@"新读取的隔离规则",@"enabled":@NO,@"fields":@[]} atIndex:0];
    catalogFixture[@"rules"] = catalogRules;
    writeTestJSON(@"state.json", catalogFixture);
    if (catalogRequest[@"id"]) writeTestJSON(@"response.json", @{@"id":catalogRequest[@"id"],@"ok":@YES,@"message":@"隔离规则目录已读取"});
    [self tick:nil];
    BOOL catalogSelectionPassed = [_rules.selectedItem.representedObject isEqual:selectedRule]
        && [_ruleFields.selectedItem.representedObject isEqual:selectedField]
        && [_ruleValue.stringValue isEqualToString:selectedValue] && _rules.numberOfItems == 3;
    [_expandedRoot layoutSubtreeIfNeeded];
    [_scrollView.documentView layoutSubtreeIfNeeded];
    NSBox *catalogBox = nil;
    for (NSView *ancestor = _rulesCatalogButton.superview; ancestor; ancestor = ancestor.superview)
        if ([ancestor isKindOfClass:NSBox.class]) { catalogBox = (NSBox *)ancestor; break; }
    NSRect catalogRect = [_rulesCatalogButton convertRect:_rulesCatalogButton.bounds toView:catalogBox];
    BOOL catalogLayoutPassed = catalogBox && NSHeight(catalogBox.frame) == 210
        && NSMinY(catalogRect) >= 0 && NSMaxY(catalogRect) <= NSHeight(catalogBox.bounds)
        && NSMinX(catalogRect) >= 0 && NSMaxX(catalogRect) <= NSWidth(catalogBox.bounds);
    BOOL unlockStartedOff = _cardAlcoholUnlock.enabled && _cardAlcoholUnlock.state == NSControlStateValueOff;
    _cardAlcoholUnlock.state = NSControlStateValueOn;
    [self toggleCardAlcoholUnlock:nil];
    NSData *unlockData = [NSData dataWithContentsOfURL:[_selfTestDirectory URLByAppendingPathComponent:@"request.json"]];
    NSDictionary *unlockRequest = unlockData ? [NSJSONSerialization JSONObjectWithData:unlockData options:0 error:nil] : nil;
    BOOL unlockActionPassed = unlockStartedOff && [unlockRequest[@"action"] isEqual:@"card_alcohol_unlock"]
        && [unlockRequest[@"enabled"] boolValue] && unlockRequest.count == 4
        && !_cardAlcoholUnlock.enabled && _cardAlcoholUnlock.state == NSControlStateValueOff;
    if (unlockRequest[@"id"]) writeTestJSON(@"response.json", @{@"id":unlockRequest[@"id"],@"ok":@NO,@"message":@"隔离测试：拒绝本次修改"});
    [self tick:nil];
    BOOL unlockRollbackPassed = _cardAlcoholUnlock.state == NSControlStateValueOff && _cardAlcoholUnlock.enabled;
    _cardAlcoholUnlock.state = NSControlStateValueOn;
    [self toggleCardAlcoholUnlock:nil];
    unlockData = [NSData dataWithContentsOfURL:[_selfTestDirectory URLByAppendingPathComponent:@"request.json"]];
    unlockRequest = unlockData ? [NSJSONSerialization JSONObjectWithData:unlockData options:0 error:nil] : nil;
    catalogFixture[@"card_alcohol_unlock_enabled"] = @YES;
    writeTestJSON(@"state.json", catalogFixture);
    if (unlockRequest[@"id"]) writeTestJSON(@"response.json", @{@"id":unlockRequest[@"id"],@"ok":@YES,@"message":@"隔离测试：已解除卡牌醉酒度限制"});
    [self tick:nil];
    BOOL unlockStatePassed = _cardAlcoholUnlock.state == NSControlStateValueOn && _cardAlcoholUnlock.enabled;
    [self renderPreviews:@"/tmp/CodexTrainer-ui-valid-state-preview"];
    writeTestJSON(@"state.json", @{@"protocol":@1,@"ready":@YES,@"features":@{},@"drinks":@[],@"cards":@[],
        @"glasses":@[],@"hand_count":@0,@"lp_diagnostics":@{@"raw_max_lp":@0},@"card_alcohol_unlock_enabled":@NO});
    [self tick:nil];
    BOOL unavailableStatePassed = !_alcoholButton.enabled && !_cardButton.enabled && !_rulesCatalogButton.enabled
        && !_cardAlcoholUnlock.enabled && _cardAlcoholUnlock.state == NSControlStateValueOff && _drinks.numberOfItems == 0
        && [_alcoholReason.stringValue containsString:@"等待发酒"] && [_cardsReason.stringValue containsString:@"尚未载入"]
        && [_handCountCurrent.stringValue containsString:@"0 张"] && [_healthReason.stringValue containsString:@"LP 上限为 0"];
    BOOL bannerUnavailablePassed = [[_expandedReadings valueForKey:@"stringValue"]
        isEqualToArray:@[@"左杯：—", @"中杯：—", @"右杯：—"]];
    [self renderPreviews:@"/tmp/CodexTrainer-ui-unavailable-state-preview"];
    writeTestJSON(@"state.json", validFixture);
    [self tick:nil];
    BOOL staleFixturePopulated = [_expandedReadings[0].stringValue isEqualToString:@"左杯：-99°"];
    NSError *staleError = nil;
    BOOL staleDateSet = [files setAttributes:@{NSFileModificationDate:[NSDate dateWithTimeIntervalSinceNow:-(kFreshSeconds + 1)]}
        ofItemAtPath:[_selfTestDirectory URLByAppendingPathComponent:@"state.json"].path error:&staleError];
    [self tick:nil];
    BOOL bannerStalePassed = staleFixturePopulated && staleDateSet && !staleError && !_state
        && [[_expandedReadings valueForKey:@"stringValue"] isEqualToArray:@[@"左杯：—", @"中杯：—", @"右杯：—"]]
        && [[_pillReadings valueForKey:@"stringValue"] isEqualToArray:@[@"左 —", @"中 —", @"右 —"]];
    [files removeItemAtURL:[_selfTestDirectory URLByAppendingPathComponent:@"state.json"] error:nil];
    [self tick:nil];
    BOOL (^dispatchHotkeyEvent)(UInt32, UInt32) = ^BOOL(UInt32 keyID, UInt32 kind) {
        EventRef event = nullptr;
        if (CreateEvent(nullptr, kEventClassKeyboard, kind, GetCurrentEventTime(), kEventAttributeNone, &event) != noErr) return NO;
        EventHotKeyID identifier = {kTrainerHotkeySignature, keyID};
        SetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, sizeof(identifier), &identifier);
        OSStatus result = TrainerHotkeyHandler(nullptr, event, (__bridge void *)self);
        ReleaseEvent(event);
        return result == noErr;
    };
    BOOL (^dispatchHotkey)(UInt32) = ^BOOL(UInt32 keyID) {
        BOOL pressed = dispatchHotkeyEvent(keyID, kEventHotKeyPressed);
        return dispatchHotkeyEvent(keyID, kEventHotKeyReleased) && pressed;
    };
    [self setExpanded:NO activate:NO];
    NSUInteger serial = _transitionSerial;
    for (NSUInteger repeat = 0; repeat < 8; ++repeat) dispatchHotkeyEvent(1, kEventHotKeyPressed);
    BOOL repeatEdgePassed = _expanded && _transitionSerial == serial + 1;
    BOOL nonactivatingPanelPassed = (_window.styleMask & NSWindowStyleMaskNonactivatingPanel) != 0
        && _window.becomesKeyOnlyIfNeeded && _window.canBecomeKeyWindow && !_window.canBecomeMainWindow
        && (_window.collectionBehavior & NSWindowCollectionBehaviorCanJoinAllApplications) != 0
        && _window.level >= NSScreenSaverWindowLevel;
    BOOL f6PreservesKeyFocus = !_window.keyWindow && !_pillWindow.keyWindow;
    BOOL f6PreservesFrontmost = NSApp.isActive == initiallyActive
        && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == initialFrontmostPID;
    dispatchHotkeyEvent(1, kEventHotKeyReleased);
    dispatchHotkeyEvent(1, kEventHotKeyPressed);
    repeatEdgePassed = repeatEdgePassed && !_expanded && _transitionSerial == serial + 2;
    dispatchHotkeyEvent(1, kEventHotKeyReleased);
    serial = _transitionSerial;
    for (NSUInteger repeat = 0; repeat < 8; ++repeat) dispatchHotkeyEvent(2, kEventHotKeyPressed);
    repeatEdgePassed = repeatEdgePassed && _hidden && _transitionSerial == serial + 1;
    BOOL reopenPreservesState = [self applicationShouldHandleReopen:NSApp hasVisibleWindows:NO] && _hidden && _transitionSerial == serial + 1;
    dispatchHotkeyEvent(2, kEventHotKeyReleased);
    dispatchHotkeyEvent(2, kEventHotKeyPressed);
    repeatEdgePassed = repeatEdgePassed && !_hidden && !_expanded && _transitionSerial == serial + 2;
    dispatchHotkeyEvent(2, kEventHotKeyReleased);
    __block NSUInteger mouseClicks = 0;
    TrainerPillView *mouseFixture = [[TrainerPillView alloc] initWithFrame:NSMakeRect(0, 0, 72, 228)];
    mouseFixture.onClick = ^{ mouseClicks++; };
    mouseFixture.trackingMouse = YES;
    [mouseFixture completeMouseUp:YES dragged:NO];
    [mouseFixture completeMouseUp:YES dragged:NO];
    mouseFixture.trackingMouse = YES;
    [mouseFixture completeMouseUp:YES dragged:YES];
    mouseFixture.trackingMouse = YES;
    [mouseFixture completeMouseUp:NO dragged:NO];
    BOOL mouseUpOncePassed = mouseClicks == 1;
    [self setExpanded:YES activate:YES];
    BOOL callbacksPassed = dispatchHotkey(2);
    BOOL hiddenFocusReleased = _hidden && !_window.visible && !_pillWindow.visible && NSApp.keyWindow != _window;
    callbacksPassed = dispatchHotkey(2) && callbacksPassed && !_hidden && !_expanded && _pillWindow.visible;
    callbacksPassed = dispatchHotkey(1) && callbacksPassed && _expanded && _window.visible;
    callbacksPassed = dispatchHotkey(2) && callbacksPassed && _hidden;
    callbacksPassed = dispatchHotkey(1) && callbacksPassed && !_hidden && _expanded;
    [self setExpanded:NO activate:NO];
    BOOL compactBoundsPassed = NSWidth(_pillWindow.frame) == 72 && NSHeight(_pillWindow.frame) == 228;
    if (!validStatePassed) [failures addObject:@"valid per-cup/card state did not enable exact controls"];
    if (!unavailableStatePassed) [failures addObject:@"unavailable state reasons or count were incorrect"];
    if (!slotRequestPassed) [failures addObject:@"per-cup request did not preserve center slot ID"];
    if (!rangeRejectionPassed || !negativeReadingFit) [failures addObject:@"signed integer range or negative capsule reading failed"];
    if (!catalogActionPassed || !catalogSelectionPassed || !catalogLayoutPassed) [failures addObject:@"rules catalog action, preserved selection, or scrolling layout failed"];
    if (!unlockActionPassed || !unlockRollbackPassed || !unlockStatePassed) [failures addObject:@"card alcohol unlock action, failure rollback, or backend state failed"];
    if (!callbacksPassed || !hiddenFocusReleased || !compactBoundsPassed) [failures addObject:@"F5/F6 callback, hide focus, or compact bounds failed"];
    if (!repeatEdgePassed || _hotkeyHeldMask != 0) [failures addObject:@"hotkey auto-repeat toggled more than one edge"];
    if (!mouseUpOncePassed || !reopenPreservesState) [failures addObject:@"mouse-up edge or application reopen changed state incorrectly"];
    if (!bannerInitialPassed || !bannerUpdatePassed || !bannerFixedHeaderPassed || !bannerTextFitPassed
        || !bannerUnavailablePassed || !bannerStalePassed)
        [failures addObject:@"fixed top reading banner failed live/negative/fallback/scroll/paused/stale checks"];
    if (!nonactivatingPanelPassed || !f6PreservesKeyFocus || !f6PreservesFrontmost)
        [failures addObject:@"F6 view mode changed app/key focus or lacks a nonactivating panel"];
    NSTimer *testTimer = [NSTimer timerWithTimeInterval:0.06 repeats:YES block:^(NSTimer *timer) {
        if (inputEventPending) {
            // Let AppKit route this own-window event through its normal input
            // loop (including the input method) before checking/closing it.
            if (++inputWaitTicks < 2) return;
            NSText *editor = self->_coinsValue.currentEditor;
            NSString *observedText = [editor.string copy];
            nativeInputDetails = @{@"editor_before":inputBeforeText ?: @"",@"editor_text":observedText ?: @"",
                @"editor_is_first_responder":@(self->_window.firstResponder == editor),@"window_key":@(self->_window.keyWindow),
                @"field_needs_panel_key":@(self->_coinsValue.needsPanelToBecomeKey),@"app_active":@(NSApp.isActive),
                @"initial_app_active":@(initiallyActive),@"frontmost_unchanged":@(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == initialFrontmostPID)};
            nativeTextInputPassed = [editor.string isEqualToString:@"1234"] && self->_window.keyWindow
                && self->_coinsValue.needsPanelToBecomeKey
                && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == initialFrontmostPID;
            // A key nonactivating panel temporarily changes AppKit's isActive
            // flag while borrowing keyboard focus. F6 view mode must preserve
            // that flag, but explicit text editing is verified by real input,
            // unchanged frontmost app, and zero activation/Space notifications.
            self->_coinsValue.enabled = NO;
            inputEventPending = NO;
        }
        BOOL desired = (step % 2) == 0;
        [self setExpanded:desired activate:desired];
        transitions++;
        if (self->_expanded != desired || (desired ? !self->_window.visible : !self->_pillWindow.visible))
            [failures addObject:[NSString stringWithFormat:@"transition %lu did not show target panel", (unsigned long)step]];
        if (self->_lastTransitionException.length) [failures addObject:self->_lastTransitionException];
        if (desired && step == 0) {
            self->_coinsValue.enabled = YES;
            self->_coinsValue.stringValue = @"123";
            // F6 deliberately leaves the keyboard with the game. Editing is a
            // separate action: a text-field click asks this panel to become key.
            // Request that same key focus before sending our own test key event.
            [self->_window makeKeyWindow];
            [self->_coinsValue selectText:nil];
            inputPassed = [self->_window makeFirstResponder:self->_coinsValue] && self->_coinsValue.currentEditor != nil;
            NSText *editor = self->_coinsValue.currentEditor;
            if (inputPassed && [editor isKindOfClass:NSTextView.class]) {
                inputBeforeText = [editor.string copy];
                [(NSTextView *)editor setSelectedRange:NSMakeRange(editor.string.length, 0)];
                NSEvent *key = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                    timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:self->_window.windowNumber
                    context:nil characters:@"4" charactersIgnoringModifiers:@"4" isARepeat:NO keyCode:kVK_ANSI_4];
                [NSApp postEvent:key atStart:NO];
                inputEventPending = YES;
            }
            if (!inputEventPending) self->_coinsValue.enabled = NO;
        }
        step++;
        if (step < transitionLimit) return;
        [timer invalidate];
        if (!inputPassed) [failures addObject:@"expanded panel input did not accept first responder"];
        BOOL noAppActivation = appActivations == 0 && NSApp.isActive == initiallyActive;
        BOOL noSpaceChange = spaceChanges == 0;
        BOOL frontmostPreserved = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == initialFrontmostPID;
        if (!nativeTextInputPassed || !noAppActivation || !noSpaceChange || !frontmostPreserved)
            [failures addObject:@"native field input or nonactivating app/Space preservation failed"];
        [NSNotificationCenter.defaultCenter removeObserver:activationObserver];
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:spaceObserver];
        NSDictionary *report = @{@"ok":@(failures.count == 0), @"transitions":@(transitions),
            @"input_passed":@(inputPassed), @"failures":failures,
            @"native_input_details":nativeInputDetails,
            @"nonactivating_panel_passed":@(nonactivatingPanelPassed),@"f6_preserves_key_focus_passed":@(f6PreservesKeyFocus),
            @"f6_preserves_frontmost_passed":@(f6PreservesFrontmost),@"native_text_input_passed":@(nativeTextInputPassed),
            @"no_app_activation_passed":@(noAppActivation),@"no_space_change_passed":@(noSpaceChange),
            @"frontmost_preserved_passed":@(frontmostPreserved),@"app_activation_count":@(appActivations),@"space_change_count":@(spaceChanges),
            @"pid":@(NSProcessInfo.processInfo.processIdentifier),
            @"valid_state_passed":@(validStatePassed),@"unavailable_state_passed":@(unavailableStatePassed),
            @"alcohol_slot_request_passed":@(slotRequestPassed),@"isolated_ui_requests_sent":@4,
            @"alcohol_range_rejection_passed":@(rangeRejectionPassed),@"negative_reading_fit":@(negativeReadingFit),
            @"rules_catalog_action_passed":@(catalogActionPassed),@"rules_selection_preserved":@(catalogSelectionPassed),
            @"rules_catalog_layout_passed":@(catalogLayoutPassed),
            @"card_alcohol_unlock_action_passed":@(unlockActionPassed),@"card_alcohol_unlock_failure_rollback":@(unlockRollbackPassed),
            @"card_alcohol_unlock_state_passed":@(unlockStatePassed),
            @"single_instance_lock":gInstanceLockTestResult ?: @{},
            @"hotkey_callbacks_passed":@(callbacksPassed),@"hidden_focus_released":@(hiddenFocusReleased),
            @"hotkey_repeat_edge_passed":@(repeatEdgePassed),@"mouse_up_once_passed":@(mouseUpOncePassed),
            @"reopen_preserves_state":@(reopenPreservesState),@"held_mask_after_test":@(self->_hotkeyHeldMask),
            @"compact_bounds_passed":@(compactBoundsPassed),@"panel_level":@(self->_pillWindow.level),
            @"expanded_readings_initial_passed":@(bannerInitialPassed),@"expanded_readings_update_passed":@(bannerUpdatePassed),
            @"expanded_readings_fixed_header_passed":@(bannerFixedHeaderPassed),@"expanded_readings_text_fit_passed":@(bannerTextFitPassed),
            @"expanded_readings_unavailable_passed":@(bannerUnavailablePassed),@"expanded_readings_stale_passed":@(bannerStalePassed),
            @"game_requests_sent":@0, @"other_apps_activated":@0, @"global_hotkey_registered":@NO,
            @"explicit_test_exit":@YES};
        NSData *json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
        if (![json writeToFile:self.selfTestReportPath atomically:YES]) [failures addObject:@"could not write test report"];
        gPreviewExitCode = failures.count ? 1 : 0;
        [files removeItemAtURL:self->_selfTestDirectory error:nil];
        UILog([NSString stringWithFormat:@"self test complete transitions=%lu ok=%d", (unsigned long)transitions, failures.count == 0]);
        std::exit(gPreviewExitCode);
    }];
    [[NSRunLoop mainRunLoop] addTimer:testTimer forMode:NSRunLoopCommonModes];
}

- (void)togglePanels:(id)sender {
    NSString *source = [sender isKindOfClass:NSString.class] ? sender :
        ([sender isKindOfClass:NSMenuItem.class] ? @"status_menu" : @"collapse_button");
    if (!_previewMode && !_selfTestMode) [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"TrainerPanelExplicitStateChosen"];
    [self setExpanded:_hidden ? YES : !_expanded activate:NO source:source];
}

- (void)toggleHidden:(id)sender {
    NSString *source = [sender isKindOfClass:NSString.class] ? sender : @"status_menu_hide";
    if (_transitioning) return;
    if (!_previewMode && !_selfTestMode) [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"TrainerPanelExplicitStateChosen"];
    if (!_hidden) {
        _transitionSerial++;
        [_window orderOut:nil];
        [_pillWindow orderOut:nil];
        _expanded = NO;
        _hidden = YES;
        [self saveAnchor];
        [self publishUIStatus];
        UILog([NSString stringWithFormat:@"hidden source=%@ serial=%lu: both own panels ordered out", source, (unsigned long)_transitionSerial]);
    } else {
        [self setExpanded:NO activate:NO source:source];
        UILog(@"F5 restored: nonactivating collapsed panel only");
    }
}

- (void)handleHotkey:(UInt32)identifier pressed:(BOOL)pressed {
    UInt32 bit = 1u << identifier;
    NSString *name = identifier == 1 ? @"F6" : @"F5";
    if (!pressed) {
        _hotkeyHeldMask &= ~bit;
        _hotkeyRepeatLoggedMask &= ~bit;
        UILog([NSString stringWithFormat:@"hotkey %@ released", name]);
        return;
    }
    if ((_hotkeyHeldMask & bit) != 0) {
        if ((_hotkeyRepeatLoggedMask & bit) == 0) UILog([NSString stringWithFormat:@"hotkey %@ repeat ignored until release", name]);
        _hotkeyRepeatLoggedMask |= bit;
        return;
    }
    _hotkeyHeldMask |= bit;
    UILog([NSString stringWithFormat:@"hotkey %@ pressed edge", name]);
    if (identifier == 1) [self togglePanels:@"hotkey_F6_edge"];
    else [self toggleHidden:@"hotkey_F5_edge"];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    (void)flag;
    UILog(@"application reopen: preserving explicit panel state");
    if (!_hidden) [(_expanded ? _window : _pillWindow) orderFrontRegardless];
    return YES;
}

- (void)toggleModification:(id)sender {
    (void)sender;
    [self refreshControls];
    [self setResult:_allowModify.state == NSControlStateValueOn ? @"已允许后续修改操作" : @"已暂停后续修改；仍持续读取游戏状态" error:NO];
}

- (BOOL)renderView:(NSView *)view path:(NSString *)path {
    [view layoutSubtreeIfNeeded];
    NSMutableArray<NSView *> *pending = [NSMutableArray arrayWithObject:view];
    while (pending.count) {
        NSView *item = pending.lastObject;
        [pending removeLastObject];
        [item setNeedsDisplayInRect:item.bounds];
        [pending addObjectsFromArray:item.subviews];
    }
    NSBitmapImageRep *bitmap = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    if (!bitmap) return NO;
    // Draw the complete owned view tree into a fresh bitmap. Reusing AppKit's
    // scrolling display cache can omit clean header/footer regions offscreen.
    // The bitmap context already applies the display's backing scale.
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:context];
    [[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua] performAsCurrentDrawingAppearance:^{
        [view displayRectIgnoringOpacity:view.bounds inContext:context];
    }];
    [NSGraphicsContext restoreGraphicsState];
    NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return png && [png writeToFile:path atomically:YES];
}

- (BOOL)renderPreviews:(NSString *)directory {
    NSError *error = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&error]) return NO;
    [_expandedRoot layoutSubtreeIfNeeded];
    [_scrollView.documentView layoutSubtreeIfNeeded];
    BOOL ok = [self renderView:_expandedRoot path:[directory stringByAppendingPathComponent:@"expanded.png"]];
    ok = [self renderView:_pillWindow.contentView path:[directory stringByAppendingPathComponent:@"collapsed.png"]] && ok;
    NSArray *actual = [_pillReadings valueForKey:@"stringValue"];
    NSArray *actualColors = [_pillReadings valueForKey:@"textColor"];
    for (NSUInteger index = 0; index < _pillReadings.count; ++index) _pillReadings[index].stringValue = @[@"左 —", @"中 —", @"右 —"][index];
    ok = [self renderView:_pillWindow.contentView path:[directory stringByAppendingPathComponent:@"collapsed-missing.png"]] && ok;
    // These are explicit rendering fixtures, not game state and not IPC data.
    for (NSUInteger index = 0; index < _pillReadings.count; ++index) {
        _pillReadings[index].stringValue = @[@"左 12°", @"中 34°", @"右 56°"][index];
        _pillReadings[index].textColor = [NSColor colorWithWhite:0.96 alpha:1];
    }
    ok = [self renderView:_pillWindow.contentView path:[directory stringByAppendingPathComponent:@"collapsed-values-preview.png"]] && ok;
    for (NSUInteger index = 0; index < _pillReadings.count; ++index) {
        _pillReadings[index].stringValue = actual[index];
        _pillReadings[index].textColor = actualColors[index];
    }
    return ok;
}

- (void)buildMenu {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    NSMenuItem *application = [[NSMenuItem alloc] initWithTitle:@"酒鬼女神修改器" action:nil keyEquivalent:@""];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"酒鬼女神修改器"];
    [appMenu addItemWithTitle:@"退出修改器" action:@selector(terminate:) keyEquivalent:@"q"];
    application.submenu = appMenu;
    [menu addItem:application];
    NSMenuItem *edit = [[NSMenuItem alloc] initWithTitle:@"编辑" action:nil keyEquivalent:@""];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"编辑"];
    [editMenu addItemWithTitle:@"撤销" action:@selector(undo:) keyEquivalent:@"z"];
    [editMenu addItem:NSMenuItem.separatorItem];
    [editMenu addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"复制" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    edit.submenu = editMenu;
    [menu addItem:edit];
    NSApp.mainMenu = menu;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    UILog(@"last-window-close termination suppressed; explicit Quit is required");
    return NO;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    (void)sender;
    UILog(@"application termination explicitly requested");
    return NSTerminateNow;
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (sender == _window || sender == _pillWindow) {
        UILog(@"panel close converted to collapse");
        [self setExpanded:NO activate:YES];
        return NO;
    }
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    UILog(@"application will terminate");
    [_timer invalidate];
    [_ackTimer invalidate];
    if (_hotkeyRef) UnregisterEventHotKey(_hotkeyRef);
    if (_hideHotkeyRef) UnregisterEventHotKey(_hideHotkeyRef);
    if (_hotkeyHandlerRef) RemoveEventHandler(_hotkeyHandlerRef);
    if (_statusItem) [NSStatusBar.systemStatusBar removeStatusItem:_statusItem];
}

- (BOOL)feature:(NSString *)key {
    NSDictionary *features = _state[@"features"];
    id value = [features isKindOfClass:NSDictionary.class] ? features[key] : nil;
    return IsNumber(value) && [value boolValue];
}

- (void)setResult:(NSString *)message error:(BOOL)error {
    _resultLabel.stringValue = message ?: @"";
    _resultLabel.textColor = error ? NSColor.systemRedColor : NSColor.labelColor;
}

- (void)syncPopup:(NSPopUpButton *)popup entries:(id)entries numeric:(BOOL)numeric {
    id previousID = popup.selectedItem.representedObject;
    NSMutableArray<NSDictionary *> *valid = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    if ([entries isKindOfClass:NSArray.class]) {
        for (id entry in entries) {
            if (![entry isKindOfClass:NSDictionary.class]) continue;
            id identifier = entry[@"id"];
            BOOL validID = numeric ? (IsNumber(identifier) && std::isfinite([identifier doubleValue]) &&
                [identifier doubleValue] == [identifier longLongValue] && [identifier longLongValue] >= 0 &&
                [identifier longLongValue] <= INT_MAX) : (IsString(identifier) && [identifier length] > 0);
            NSString *name = Text(entry[@"name"]);
            if (!validID || !name.length || [seen containsObject:identifier]) continue;
            [seen addObject:identifier];
            [valid addObject:@{@"id": identifier, @"name": name}];
        }
    }
    // Avoid tearing down an open menu when the incoming list has not changed.
    BOOL same = popup.numberOfItems == static_cast<NSInteger>(valid.count);
    if (same) {
        for (NSUInteger i = 0; i < valid.count; ++i) {
            NSMenuItem *item = [popup itemAtIndex:i];
            if (![item.representedObject isEqual:valid[i][@"id"]] || ![item.title isEqual:valid[i][@"name"]]) {
                same = NO;
                break;
            }
        }
    }
    if (same) return;
    [popup removeAllItems];
    for (NSDictionary *entry in valid) {
        // Adding NSMenuItems directly preserves two entries with the same visible name.
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:entry[@"name"] action:nil keyEquivalent:@""];
        item.representedObject = entry[@"id"];
        [popup.menu addItem:item];
        if ([entry[@"id"] isEqual:previousID]) [popup selectItem:item];
    }
}

- (void)syncDrinkChoices {
    NSMutableArray *choices = [NSMutableArray array];
    id entries = _state[@"drinks"];
    NSDictionary *slots = @{@"left":@"左杯", @"center":@"中杯", @"right":@"右杯"};
    if ([entries isKindOfClass:NSArray.class]) {
        for (id entry in entries) {
            if (![entry isKindOfClass:NSDictionary.class]) continue;
            NSString *identifier = Text(entry[@"id"]);
            NSString *slot = slots[identifier];
            if (!slot) continue; // Only IDs actually supplied by the current state.
            NSString *name = Text(entry[@"name"]);
            if (!name.length) name = slot;
            else if (![name hasPrefix:slot]) name = [NSString stringWithFormat:@"%@ · %@", slot, name];
            [choices addObject:@{@"id":identifier,@"name":name}];
        }
    }
    [self syncPopup:_drinks entries:choices numeric:NO];
}

- (NSString *)commandGateReason {
    if (!_state) return @"游戏连接不可用；等待读取新的状态";
    if (_allowModify.state != NSControlStateValueOn) return @"已暂停修改；请打开顶部“允许修改”";
    if (_client->busy()) return @"正在等待上一项操作确认";
    return nil;
}

- (void)availability:(NSTextField *)label available:(BOOL)available unavailable:(NSString *)unavailable ready:(NSString *)ready {
    NSString *gate = [self commandGateReason];
    label.stringValue = gate.length ? gate : (available ? ready : unavailable);
}

- (void)renderGlasses {
    NSArray *order = @[@"left", @"middle", @"right"];
    NSDictionary *names = @{@"left": @"左杯", @"middle": @"中杯", @"right": @"右杯"};
    NSArray *shortNames = @[@"左", @"中", @"右"];
    NSMutableDictionary *bySlot = [NSMutableDictionary dictionary];
    id glasses = _state[@"glasses"];
    if ([glasses isKindOfClass:NSArray.class]) {
        for (id glass in glasses) {
            if (![glass isKindOfClass:NSDictionary.class]) continue;
            NSString *slot = Text(glass[@"slot"]);
            if ([slot isEqualToString:@"center"]) slot = @"middle";
            if ([order containsObject:slot]) bySlot[slot] = glass;
        }
    }
    NSMutableArray *lines = [NSMutableArray array];
    NSNumberFormatter *format = [[NSNumberFormatter alloc] init];
    format.maximumFractionDigits = 2;
    format.minimumFractionDigits = 0;
    format.usesGroupingSeparator = NO;
    format.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
    NSUInteger availableCount = 0;
    for (NSUInteger index = 0; index < order.count; ++index) {
        NSString *slot = order[index];
        NSDictionary *glass = bySlot[slot];
        id alcohol = glass[@"effective_alcohol"];
        if (!IsNumber(alcohol) || !std::isfinite([alcohol doubleValue])) alcohol = glass[@"alcohol"];
        NSString *drink = Text(glass[@"name"]);
        BOOL hasValue = _state && IsNumber(alcohol) && std::isfinite([alcohol doubleValue]);
        if (hasValue) availableCount++;
        NSString *value = hasValue ? [[format stringFromNumber:alcohol] stringByAppendingString:@"°"] : @"—";
        [lines addObject:[NSString stringWithFormat:@"%@：%@%@%@", names[slot], drink,
            drink.length ? @" · " : @"", value]];
        if (index < _pillReadings.count) {
            _pillReadings[index].stringValue = [NSString stringWithFormat:@"%@ %@", shortNames[index], value];
            _pillReadings[index].textColor = hasValue ? [NSColor colorWithWhite:0.96 alpha:1] : [NSColor colorWithWhite:0.64 alpha:1];
        }
        if (index < _expandedReadings.count) {
            _expandedReadings[index].stringValue = [NSString stringWithFormat:@"%@：%@", names[slot], value];
            _expandedReadings[index].textColor = hasValue ? [NSColor colorWithWhite:0.96 alpha:1] : [NSColor colorWithWhite:0.64 alpha:1];
        }
    }
    _glassLabel.stringValue = [lines componentsJoinedByString:@"\n"];
    _glassLabel.textColor = [NSColor colorWithWhite:0.90 alpha:1];
    _glassesReason.stringValue = !_state ? @"连接不可用，实时读数已清空" :
        (availableCount ? [NSString stringWithFormat:@"当前有 %lu 杯实际读数", (unsigned long)availableCount] : @"酒杯尚未摆上桌；等待发酒");
    _pillStateDot.layer.backgroundColor = (_state ? [NSColor colorWithCalibratedRed:0.31 green:0.87 blue:0.81 alpha:1] : NSColor.secondaryLabelColor).CGColor;
}

- (void)refreshControls {
    BOOL idle = !_client->busy() && _allowModify.state == NSControlStateValueOn;
    BOOL coins = idle && [self feature:@"coins"];
    _coinsValue.enabled = coins;
    _coinsButton.enabled = coins;
    BOOL alcohol = idle && [self feature:@"alcohol"] && _drinks.numberOfItems > 0;
    _drinks.enabled = alcohol;
    _alcoholValue.enabled = alcohol;
    _alcoholButton.enabled = alcohol;
    BOOL cards = idle && [self feature:@"cards"] && _cards.numberOfItems > 0;
    _cards.enabled = cards;
    _cardCount.enabled = cards;
    _cardButton.enabled = cards;
    _cardMax.enabled = idle && [self feature:@"card_max"];
    _cardBoost.enabled = idle && [self feature:@"card_boost"];
    _cardAlcoholUnlock.enabled = idle && [self feature:@"card_alcohol_unlock"];
    _cardMax.state = _cardMaxConfirmed ? NSControlStateValueOn : NSControlStateValueOff;
    _cardBoost.state = _cardBoostConfirmed ? NSControlStateValueOn : NSControlStateValueOff;
    _cardAlcoholUnlock.state = _cardAlcoholUnlockConfirmed ? NSControlStateValueOn : NSControlStateValueOff;
    NSString *maxMessage = Text(_state[@"card_upgrades_message"]);
    NSString *boostMessage = Text(_state[@"card_boost_message"]);
    NSString *unlockMessage = Text(_state[@"card_alcohol_unlock_message"]);
    _cardMaxMessage.stringValue = maxMessage.length ? maxMessage :
        ([self feature:@"card_max"] ? @"游戏卡牌升级接口已就绪" : @"等待游戏卡牌升级接口就绪");
    _cardBoostMessage.stringValue = boostMessage.length ? boostMessage :
        ([self feature:@"card_boost"] ? @"概率与女神双杯接口已就绪" : @"等待概率与女神双杯接口核验");
    _cardAlcoholUnlockMessage.stringValue = unlockMessage.length ? unlockMessage :
        ([self feature:@"card_alcohol_unlock"] ? @"卡牌醉酒度限制接口已就绪" : @"等待卡牌醉酒度限制接口核验");
    BOOL health = idle && [self feature:@"max_health"];
    _playerValue.enabled = health;
    _playerButton.enabled = health;
    BOOL alcoholMax = idle && [self feature:@"max_alcohol"];
    _playerAlcoholValue.enabled = alcoholMax;
    _opponentAlcoholValue.enabled = alcoholMax;
    _playerAlcoholButton.enabled = alcoholMax;
    _opponentAlcoholButton.enabled = alcoholMax;
    BOOL handLimit = idle && [self feature:@"hand_limit"];
    _handLimitValue.enabled = handLimit;
    _handLimitButton.enabled = handLimit;
    BOOL hasRule = [self selectedRule] != nil;
    BOOL rules = idle && [self feature:@"rules"] && hasRule;
    BOOL ruleValues = idle && [self feature:@"rule_values"] && [self ruleCapability:@"values"] && hasRule;
    _rules.enabled = idle && _state && _rules.numberOfItems > 0 &&
        ([self feature:@"rules"] || [self feature:@"rule_values"]);
    _ruleApplyButton.enabled = rules && [self ruleCapability:@"add"];
    _rulesCatalogButton.enabled = idle && [self feature:@"rules_catalog"];
    id selectedEnabled = [self selectedRule][@"enabled"];
    _ruleRemoveButton.enabled = rules && [self ruleCapability:@"remove"] && IsNumber(selectedEnabled) && [selectedEnabled boolValue];
    _ruleFields.enabled = ruleValues && _ruleFields.numberOfItems > 0;
    id fieldValue = [self selectedRuleField][@"value"];
    BOOL hasField = IsNumber(fieldValue) && std::isfinite([fieldValue doubleValue]);
    _ruleValue.enabled = ruleValues && hasField;
    _ruleValueButton.enabled = ruleValues && hasField;
    [self updateRuleStatus];
    BOOL levels = idle && [self feature:@"level"] && _levels.numberOfItems > 0;
    _levels.enabled = levels;
    _levelButton.enabled = levels;
    [self availability:_coinsReason available:[self feature:@"coins"] unavailable:@"鬼币读写接口当前不可用" ready:@"设定当前鬼币余额"];
    [self availability:_alcoholReason available:([self feature:@"alcohol"] && _drinks.numberOfItems > 0)
        unavailable:_drinks.numberOfItems == 0 ? @"酒杯尚未摆上桌；等待发酒" : @"当前杯调酒写入接口尚未就绪"
        ready:@"选择左杯、中杯或右杯，只修改所选当前杯"];
    [self availability:_cardsReason available:([self feature:@"cards"] && _cards.numberOfItems > 0)
        unavailable:_cards.numberOfItems == 0 ? @"尚未载入可用卡牌；列表随游戏载入更新" : @"发卡接口当前不可用"
        ready:[NSString stringWithFormat:@"可选择 %ld 种卡牌；数量为本次新增张数", (long)_cards.numberOfItems]];
    NSString *handReason = Text(_state[@"hand_limit_message"]);
    [self availability:_handLimitReason available:[self feature:@"hand_limit"]
        unavailable:handReason.length ? handReason : @"玩家有效手牌上限暂不可读取"
        ready:@"修改有效上限；已有手牌不会自动减少"];
    id diagnostics = _state[@"lp_diagnostics"];
    id maxLP = [diagnostics isKindOfClass:NSDictionary.class] ? diagnostics[@"raw_max_lp"] : nil;
    NSString *healthReason = IsNumber(maxLP) && [maxLP doubleValue] == 0 ?
        @"当前 LP 上限为 0，暂不能修改生命；耐受见下方" : @"当前未提供可修改的玩家生命 LP";
    [self availability:_healthReason available:[self feature:@"max_health"] unavailable:healthReason ready:@"只修改玩家生命 LP；女神耐受见下方"];
    [self availability:_alcoholMaxReason available:[self feature:@"max_alcohol"]
        unavailable:@"双方耐受接口尚未同时就绪" ready:@"分别修改玩家与女神的酒精耐受上限"];
    NSString *levelReason = Text(_state[@"level_message"]);
    [self availability:_levelReason available:([self feature:@"level"] && _levels.numberOfItems > 0)
        unavailable:levelReason.length ? levelReason : @"当前选关流程尚未开放" ready:@"选择并切换当前关卡"];
    NSString *gate = [self commandGateReason];
    if (gate.length) {
        _cardMaxMessage.stringValue = gate;
        _cardBoostMessage.stringValue = gate;
        _cardAlcoholUnlockMessage.stringValue = gate;
    }
    [self renderGlasses];
}

- (BOOL)consumeReply {
    if (auto reply = _client->poll()) {
        NSString *action = Text(reply->request[@"action"]);
        if (reply->ok && [action isEqualToString:@"card_max"]) _cardMaxConfirmed = [reply->request[@"enabled"] boolValue];
        if (reply->ok && [action isEqualToString:@"card_boost"]) _cardBoostConfirmed = [reply->request[@"enabled"] boolValue];
        if (reply->ok && [action isEqualToString:@"card_alcohol_unlock"]) _cardAlcoholUnlockConfirmed = [reply->request[@"enabled"] boolValue];
        [self setResult:reply->message error:!reply->ok];
        return YES;
    }
    return NO;
}

- (void)pollAcknowledgement:(NSTimer *)timer {
    (void)timer;
    if (!_client || !_client->busy()) return;
    if ([self consumeReply]) {
        if (_state) _connectionLabel.stringValue = @"游戏已连接";
        [self refreshControls];
        [self publishUIStatus];
    }
}

- (void)tick:(NSTimer *)timer {
    (void)timer;
    [self consumeReply];
    NSString *reason = nil;
    _state = _client->state(&reason);
    if (_state) {
        if (IsNumber(_state[@"card_max_enabled"])) _cardMaxConfirmed = [_state[@"card_max_enabled"] boolValue];
        if (IsNumber(_state[@"card_boost_enabled"])) _cardBoostConfirmed = [_state[@"card_boost_enabled"] boolValue];
        if (IsNumber(_state[@"card_alcohol_unlock_enabled"])) _cardAlcoholUnlockConfirmed = [_state[@"card_alcohol_unlock_enabled"] boolValue];
        _connectionLabel.stringValue = _client->busy() ? @"游戏已连接 · 等待操作确认" : @"游戏已连接";
        _connectionLabel.textColor = NSColor.systemGreenColor;
        NSDictionary *featureNames = @{@"coins": @"鬼币", @"alcohol": @"酒度数", @"cards": @"给卡",
            @"hand_limit": @"手牌上限", @"max_health": @"生命 LP", @"max_alcohol": @"双方耐受",
            @"rules": @"女神规则", @"rule_values": @"规则数值", @"level": @"选关",
            @"card_max": @"卡牌满级", @"card_boost": @"概率与双杯"};
        NSMutableArray *available = [NSMutableArray array];
        for (NSString *key in @[@"coins", @"alcohol", @"cards", @"hand_limit", @"max_health", @"max_alcohol", @"rules", @"rule_values", @"level", @"card_max", @"card_boost"])
            if ([self feature:key]) [available addObject:featureNames[key]];
        _gameMessage.stringValue = available.count ? [@"当前可用：" stringByAppendingString:[available componentsJoinedByString:@"、"]] : @"等待各项游戏接口就绪";
        _gameMessage.hidden = NO;
        [self syncDrinkChoices];
        [self syncPopup:_cards entries:_state[@"cards"] numeric:NO];
        [self syncPopup:_levels entries:_state[@"levels"] numeric:YES];
        [self syncPopup:_rules entries:_state[@"rules"] numeric:NO];
        [self syncRuleFields];
        _coinsCurrent.stringValue = IsNumber(_state[@"coins"]) ?
            [NSString stringWithFormat:@"当前鬼币：%@", _state[@"coins"]] : @"当前鬼币：—";
        _playerCurrent.stringValue = IsNumber(_state[@"player_max"]) ?
            [NSString stringWithFormat:@"玩家 LP 上限：%@", _state[@"player_max"]] : @"玩家 LP 上限：—";
        _playerAlcoholCurrent.stringValue = IsNumber(_state[@"player_alcohol_max"]) ?
            [NSString stringWithFormat:@"玩家耐受上限：%@", _state[@"player_alcohol_max"]] : @"玩家耐受上限：—";
        _opponentAlcoholCurrent.stringValue = IsNumber(_state[@"opponent_alcohol_max"]) ?
            [NSString stringWithFormat:@"女神耐受上限：%@", _state[@"opponent_alcohol_max"]] : @"女神耐受上限：—";
        _handLimitCurrent.stringValue = IsNumber(_state[@"hand_limit"]) ?
            [NSString stringWithFormat:@"当前手牌上限：%@", _state[@"hand_limit"]] : @"当前手牌上限：—";
        _handCountCurrent.stringValue = IsNumber(_state[@"hand_count"]) ?
            [NSString stringWithFormat:@"当前手牌：%@ 张", _state[@"hand_count"]] : @"当前手牌：—";
    } else {
        _connectionLabel.stringValue = reason ?: @"等待游戏连接";
        _connectionLabel.textColor = NSColor.secondaryLabelColor;
        _gameMessage.stringValue = @"功能会在游戏接口就绪后启用";
        _gameMessage.hidden = NO;
        _coinsCurrent.stringValue = @"当前鬼币：—";
        _playerCurrent.stringValue = @"玩家 LP 上限：—";
        _playerAlcoholCurrent.stringValue = @"玩家耐受上限：—";
        _opponentAlcoholCurrent.stringValue = @"女神耐受上限：—";
        _handLimitCurrent.stringValue = @"当前手牌上限：—";
        _handCountCurrent.stringValue = @"当前手牌：—";
        // Retain disabled choices so a brief disconnect does not discard a selection.
    }
    [self refreshControls];
    [self publishUIStatus];
}

- (void)send:(NSDictionary *)request feature:(NSString *)feature {
    if (_allowModify.state != NSControlStateValueOn) {
        [self setResult:@"当前已暂停修改，请先打开“允许修改”" error:YES];
        return;
    }
    // Recheck freshness at the point of action, not just at the last timer tick.
    NSString *reason = nil;
    _state = _client->state(&reason);
    if (!_state || ![self feature:feature]) {
        [self setResult:reason.length ? reason : @"游戏当前未提供此功能" error:YES];
        [self refreshControls];
        return;
    }
    NSString *action = Text(request[@"action"]);
    if (([action isEqualToString:@"rules"] && ![self ruleCapability:[request[@"enabled"] boolValue] ? @"add" : @"remove"]) ||
        ([action isEqualToString:@"rule_value"] && ![self ruleCapability:@"values"])) {
        [self setResult:@"游戏当前未提供所选规则操作" error:YES];
        [self refreshControls];
        return;
    }
    if (!_client->send(request, &reason)) {
        [self setResult:[@"无法提交操作：" stringByAppendingString:reason ?: @"未知错误"] error:YES];
    } else {
        [self setResult:@"操作已提交，等待游戏确认…" error:NO];
        _connectionLabel.stringValue = @"游戏已连接 · 等待操作确认";
    }
    [self refreshControls];
}

- (void)setCoins:(id)sender {
    (void)sender;
    NSNumber *value = nil;
    if (!ReadInteger(_coinsValue, 0, INT_MAX, &value)) {
        [self setResult:@"鬼币请输入 0–2147483647 的整数" error:YES];
        return;
    }
    [self send:@{@"action": @"coins", @"value": value} feature:@"coins"];
}

- (void)setAlcohol:(id)sender {
    (void)sender;
    NSNumber *value = nil;
    NSString *identifier = _drinks.selectedItem.representedObject;
    if (!IsString(identifier) || ![@[@"left",@"center",@"right"] containsObject:identifier]) {
        [self setResult:@"请先选择当前左杯、中杯或右杯" error:YES];
        return;
    }
    if (!ReadAlcohol(_alcoholValue, &value)) {
        [self setResult:@"度数请输入 -99 到 99 的整数" error:YES];
        return;
    }
    [self send:@{@"action": @"alcohol", @"drink_id": identifier, @"value": value} feature:@"alcohol"];
}

- (void)giveCard:(id)sender {
    (void)sender;
    NSNumber *count = nil;
    NSString *identifier = _cards.selectedItem.representedObject;
    if (!IsString(identifier) || !identifier.length) {
        [self setResult:@"请先选择游戏提供的卡牌" error:YES];
        return;
    }
    if (!ReadInteger(_cardCount, 1, 99, &count)) {
        [self setResult:@"卡牌数量请输入 1–99 的整数" error:YES];
        return;
    }
    [self send:@{@"action": @"give_card", @"card_id": identifier, @"count": count} feature:@"cards"];
}

- (void)toggleCardMax:(id)sender {
    (void)sender;
    BOOL enabled = _cardMax.state == NSControlStateValueOn;
    _cardMax.state = _cardMaxConfirmed ? NSControlStateValueOn : NSControlStateValueOff;
    [self send:@{@"action": @"card_max", @"enabled": @(enabled)} feature:@"card_max"];
}

- (void)toggleCardBoost:(id)sender {
    (void)sender;
    BOOL enabled = _cardBoost.state == NSControlStateValueOn;
    _cardBoost.state = _cardBoostConfirmed ? NSControlStateValueOn : NSControlStateValueOff;
    [self send:@{@"action": @"card_boost", @"enabled": @(enabled)} feature:@"card_boost"];
}

- (void)toggleCardAlcoholUnlock:(id)sender {
    (void)sender;
    BOOL enabled = _cardAlcoholUnlock.state == NSControlStateValueOn;
    _cardAlcoholUnlock.state = _cardAlcoholUnlockConfirmed ? NSControlStateValueOn : NSControlStateValueOff;
    [self send:@{@"action":@"card_alcohol_unlock",@"enabled":@(enabled)} feature:@"card_alcohol_unlock"];
}

- (void)setMaximum:(NSTextField *)input who:(NSString *)who {
    NSNumber *value = nil;
    if (!ReadInteger(input, 1, 1000000, &value)) {
        [self setResult:@"玩家 LP 上限请输入 1–1000000 的整数" error:YES];
        return;
    }
    [self send:@{@"action": @"max_health", @"who": who, @"value": value} feature:@"max_health"];
}

- (void)setPlayerMax:(id)sender {
    (void)sender;
    [self setMaximum:_playerValue who:@"player"];
}

- (void)setAlcoholMaximum:(NSTextField *)input who:(NSString *)who {
    NSNumber *value = nil;
    if (!ReadInteger(input, 1, 1000000, &value)) {
        [self setResult:@"耐受上限请输入 1–1000000 的整数" error:YES];
        return;
    }
    [self send:@{@"action": @"max_alcohol", @"who": who, @"value": value} feature:@"max_alcohol"];
}

- (void)setPlayerAlcoholMax:(id)sender {
    (void)sender;
    [self setAlcoholMaximum:_playerAlcoholValue who:@"player"];
}

- (void)setOpponentAlcoholMax:(id)sender {
    (void)sender;
    [self setAlcoholMaximum:_opponentAlcoholValue who:@"opponent"];
}

- (void)setHandLimit:(id)sender {
    (void)sender;
    NSNumber *value = nil;
    if (!ReadInteger(_handLimitValue, 1, 1000, &value)) {
        [self setResult:@"手牌上限请输入 1–1000 的整数" error:YES];
        return;
    }
    [self send:@{@"action": @"hand_limit", @"value": value} feature:@"hand_limit"];
}

- (NSDictionary *)selectedRule {
    id identifier = _rules.selectedItem.representedObject;
    id entries = _state[@"rules"];
    if ([entries isKindOfClass:NSArray.class]) {
        for (id entry in entries) {
            if ([entry isKindOfClass:NSDictionary.class] && [entry[@"id"] isEqual:identifier]) return entry;
        }
    }
    return nil;
}

- (NSDictionary *)selectedRuleField {
    id identifier = _ruleFields.selectedItem.representedObject;
    id entries = [self selectedRule][@"fields"];
    if ([entries isKindOfClass:NSArray.class]) {
        for (id entry in entries) {
            if ([entry isKindOfClass:NSDictionary.class] && [entry[@"id"] isEqual:identifier]) return entry;
        }
    }
    return nil;
}

- (BOOL)ruleCapability:(NSString *)key {
    id capabilities = _state[@"rule_capabilities"];
    id value = [capabilities isKindOfClass:NSDictionary.class] ? capabilities[key] : nil;
    return IsNumber(value) && [value boolValue];
}

- (void)syncRuleFields {
    [self syncPopup:_ruleFields entries:[self selectedRule][@"fields"] numeric:NO];
}

- (void)updateRuleStatus {
    NSDictionary *rule = [self selectedRule];
    NSString *gate = [self commandGateReason];
    if (gate.length) {
        _ruleStatus.stringValue = gate;
    } else if (!rule) {
        _ruleStatus.stringValue = @"当前没有可选择的女神规则对象";
    } else if (![self feature:@"rules"] && ![self feature:@"rule_values"]) {
        _ruleStatus.stringValue = @"当前女神规则修改接口尚未就绪";
    } else {
        _ruleStatus.stringValue = IsNumber(rule[@"enabled"]) && [rule[@"enabled"] boolValue] ?
            @"当前：已生效" : @"当前：未生效";
    }
    NSDictionary *field = [self selectedRuleField];
    id value = field[@"value"];
    if (!_state || !IsNumber(value) || !std::isfinite([value doubleValue])) {
        _ruleFieldCurrent.stringValue = !_state ? @"连接不可用，暂无可调参数" :
            (rule && IsNumber(rule[@"enabled"]) && ![rule[@"enabled"] boolValue] ?
                @"先开启所选规则，再选择已核验参数" : @"所选规则当前没有已核验可调参数");
        if (!_ruleValue.currentEditor) _ruleValue.stringValue = @"";
        return;
    }
    NSMutableString *description = [NSMutableString stringWithFormat:@"当前数值：%@", value];
    if (IsNumber(field[@"integer"]) && [field[@"integer"] boolValue]) [description appendString:@"（整数）"];
    id minimum = field[@"min"], maximum = field[@"max"];
    if (IsNumber(minimum) && std::isfinite([minimum doubleValue])) [description appendFormat:@"，最小 %@", minimum];
    if (IsNumber(maximum) && std::isfinite([maximum doubleValue])) [description appendFormat:@"，最大 %@", maximum];
    _ruleFieldCurrent.stringValue = description;
    NSString *key = [NSString stringWithFormat:@"%@|%@", Text(rule[@"id"]), Text(field[@"id"])];
    if (![_ruleFieldKey isEqual:key] || !_ruleValue.currentEditor) _ruleValue.stringValue = [value stringValue];
    _ruleFieldKey = key;
}

- (void)ruleSelectionChanged:(id)sender {
    (void)sender;
    [self syncRuleFields];
    [self refreshControls];
}

- (void)ruleFieldSelectionChanged:(id)sender {
    (void)sender;
    [self refreshControls];
}

- (void)applyRule:(id)sender {
    (void)sender;
    NSString *identifier = _rules.selectedItem.representedObject;
    if (!IsString(identifier) || !identifier.length) {
        [self setResult:@"请先选择游戏提供的女神规则" error:YES];
        return;
    }
    [self send:@{@"action": @"rules", @"rule_id": identifier, @"enabled": @YES} feature:@"rules"];
}

- (void)readRulesCatalog:(id)sender {
    (void)sender;
    [self send:@{@"action":@"rules_catalog"} feature:@"rules_catalog"];
}

- (void)removeRule:(id)sender {
    (void)sender;
    NSString *identifier = _rules.selectedItem.representedObject;
    if (!IsString(identifier) || !identifier.length || ![self ruleCapability:@"remove"]) {
        [self setResult:@"游戏当前未提供规则移除接口" error:YES];
        return;
    }
    [self send:@{@"action": @"rules", @"rule_id": identifier, @"enabled": @NO} feature:@"rules"];
}

- (void)setRuleValue:(id)sender {
    (void)sender;
    NSDictionary *rule = [self selectedRule];
    NSDictionary *field = [self selectedRuleField];
    NSNumber *value = nil;
    if (!rule || !field || ![self ruleCapability:@"values"]) {
        [self setResult:@"请先选择游戏提供的规则和数值字段" error:YES];
        return;
    }
    if (!ReadFiniteNumber(_ruleValue, &value)) {
        [self setResult:@"规则数值请输入有效数字，小数使用点号" error:YES];
        return;
    }
    double number = value.doubleValue;
    if (IsNumber(field[@"integer"]) && [field[@"integer"] boolValue] && std::trunc(number) != number) {
        [self setResult:@"所选规则字段需要整数" error:YES];
        return;
    }
    id minimum = field[@"min"], maximum = field[@"max"];
    if ((IsNumber(minimum) && number < [minimum doubleValue]) ||
        (IsNumber(maximum) && number > [maximum doubleValue])) {
        [self setResult:@"规则数值超出游戏接口提供的范围" error:YES];
        return;
    }
    [self send:@{@"action": @"rule_value", @"rule_id": rule[@"id"], @"field_id": field[@"id"], @"value": value}
        feature:@"rule_values"];
}

- (void)selectLevel:(id)sender {
    (void)sender;
    NSNumber *identifier = _levels.selectedItem.representedObject;
    if (!IsNumber(identifier)) {
        [self setResult:@"请先选择游戏提供的关卡" error:YES];
        return;
    }
    [self send:@{@"action": @"level", @"level_id": identifier} feature:@"level"];
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *previewDirectory = nil;
        NSString *reportPath = nil;
        BOOL selfTestMode = NO;
        for (int index=1; index<argc; ++index) {
            std::string argument(argv[index]);
            if (argument == "--help") {
                fprintf(stdout,"Pukey Goddess Trainer 0.4.4\n  --ipc-dir PATH   Use a codex_trainer directory (or Wine prefix/wrapper).\n  --start-hidden   Keep both own panels hidden until F5/F6.\n  --render-preview DIR\n  --ui-self-test REPORT.json\n");
                return 0;
            }
            if (argument == "--start-hidden") {
                gStartHidden = YES;
            } else if (argument == "--ipc-dir" || argument == "--prefix") {
                if (++index >= argc || std::string(argv[index]).rfind("--",0)==0) { fprintf(stderr,"Missing directory argument\n"); return 2; }
                NSString *path = [NSString stringWithUTF8String:argv[index]];
                if (!path.length) { fprintf(stderr,"Invalid directory\n"); return 2; }
                gIPCOverride = [NSURL fileURLWithPath:NormalizeIPCPath(path) isDirectory:YES];
            } else if (argument == "--render-preview") {
                if (++index >= argc || std::string(argv[index]).rfind("--",0)==0) { fprintf(stderr,"Missing preview directory\n"); return 2; }
                previewDirectory = [NSString stringWithUTF8String:argv[index]];
                if (!previewDirectory.length) { fprintf(stderr,"Invalid preview directory\n"); return 2; }
            } else if (argument == "--ui-self-test") {
                selfTestMode = YES;
                if (index+1<argc && std::string(argv[index+1]).rfind("--",0)!=0)
                    reportPath = [NSString stringWithUTF8String:argv[++index]];
                else reportPath = @"/tmp/PukeyTrainer-ui-self-test.json";
                if (!reportPath.length) { fprintf(stderr,"Invalid test report path\n"); return 2; }
            } else {
                fprintf(stderr,"Unknown option: %s\n",argv[index]); return 2;
            }
        }
        BOOL previewMode = previewDirectory.length > 0;
        if (previewMode && selfTestMode) { fprintf(stderr,"Choose one test mode\n"); return 2; }
        // Hold this descriptor until run returns. Never unlink the lock file:
        // replacing its inode would allow a concurrent second instance.
        InstanceLock instance;
        if (!previewMode && !selfTestMode) {
            NSString *directory = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/PukeyGoddessTrainer"];
            InstanceLockResult lock = instance.acquire(directory);
            if (lock == InstanceLockResult::AlreadyRunning) { UILog(@"another trainer instance is running; duplicate launch ignored"); return 0; }
            if (lock != InstanceLockResult::Acquired) return 1;
            UILog(@"single-instance lock acquired before AppKit initialization");
        } else if (selfTestMode) gInstanceLockTestResult = RunInstanceLockSelfTest();
        NSApplication *application = NSApplication.sharedApplication;
        [application setActivationPolicy:NSApplicationActivationPolicyAccessory];
        // NSApplication.delegate is weak. Keep the controller alive until run
        // actually returns, including builds with ARC lifetime optimization.
        __attribute__((objc_precise_lifetime)) TrainerDelegate *delegate = [[TrainerDelegate alloc] init];
        if (previewMode)
            delegate.previewDirectory = previewDirectory;
        if (selfTestMode)
            delegate.selfTestReportPath = reportPath;
        application.delegate = delegate;
        [application run];
    }
    return gPreviewExitCode;
}

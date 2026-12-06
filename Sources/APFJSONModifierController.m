#import "APFJSONModifierController.h"
#import "APFJSONEditorKit.h"
#import "APFPrefs.h"

static NSString *const APFResponseSampleDidChangeNotification = @"APFResponseSampleDidChangeNotification";
static const NSUInteger APFModifierMaxBodyBytes = 1048576;

#pragma mark - Config helpers

static NSDictionary *APFModifierConfig(void) {
    NSDictionary *config = [APFPrefs shared].jsonResponseModifier;
    return [config isKindOfClass:NSDictionary.class] ? config : @{};
}

static NSArray<NSDictionary *> *APFModifierRules(void) {
    id rules = APFModifierConfig()[@"rules"];
    return [rules isKindOfClass:NSArray.class] ? rules : @[];
}

static void APFModifierUpdate(void (^block)(NSMutableDictionary *config, NSMutableArray *rules)) {
    NSMutableDictionary *config = [APFModifierConfig() mutableCopy];
    NSMutableArray *rules = [NSMutableArray array];
    for (NSDictionary *rule in APFModifierRules()) [rules addObject:[rule mutableCopy]];
    block(config, rules);
    config[@"rules"] = rules;
    config[@"mode"] = @"replace_body";
    APFPrefs *prefs = [APFPrefs shared];
    prefs.jsonResponseModifier = config;
    [prefs save];   // Hot Reload through APFPrefsDidChangeNotification.
}

static NSInteger APFModifierIndexOfRule(NSString *ruleId) {
    NSArray *rules = APFModifierRules();
    for (NSInteger i = 0; i < (NSInteger)rules.count; i++) if ([rules[i][@"id"] isEqualToString:ruleId]) return i;
    return -1;
}

static BOOL APFModifierHasBody(NSDictionary *rule) {
    return [rule[@"body"] isKindOfClass:NSString.class] && [(NSString *)rule[@"body"] length] > 0;
}

#pragma mark - Sample store

@interface APFResponseSampleStore : NSObject
+ (instancetype)shared;
- (NSDictionary *)sampleForURL:(NSString *)url;
@end

@implementation APFResponseSampleStore {
    NSMutableDictionary<NSString *, NSDictionary *> *_samples;
}

+ (instancetype)shared {
    static APFResponseSampleStore *store = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [[APFResponseSampleStore alloc] init]; });
    return store;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _samples = [NSMutableDictionary dictionary];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(agentEvent:)
        name:APFAgentToolEventNotification object:nil];
    return self;
}

- (NSDictionary *)sampleForURL:(NSString *)url { return url ? _samples[url] : nil; }

- (void)agentEvent:(NSNotification *)note {
    if (![note.userInfo[@"type"] isEqualToString:@"json_response_sample"]) return;
    NSDictionary *p = note.userInfo[@"payload"];
    NSString *url = [p isKindOfClass:NSDictionary.class] && [p[@"url"] isKindOfClass:NSString.class] ? p[@"url"] : nil;
    if (!url) return;
    NSMutableDictionary *sample = [p mutableCopy];
    sample[@"receivedAt"] = [NSDate date];
    _samples[url] = sample;
    [[NSNotificationCenter defaultCenter] postNotificationName:APFResponseSampleDidChangeNotification object:nil userInfo:@{ @"url": url }];
}

@end

#pragma mark - Editor

@interface APFResponseModifierEditorController : APFToolEditorBaseController
@property (nonatomic, copy) NSString *ruleId;
@end

@implementation APFResponseModifierEditorController {
    APFJSONEditorView *_editor;
    APFJSONEditorView *_sampleView;
    UILabel *_sampleMeta;
    BOOL _dirty;
    id _observer;
}

- (void)dealloc {
    if (_observer) [[NSNotificationCenter defaultCenter] removeObserver:_observer];
}

- (NSArray<NSString *> *)panelTitles { return @[@"Response sửa", @"Mẫu gốc"]; }

- (void)markDirty { _dirty = YES; }

- (NSDictionary *)rule {
    NSInteger index = APFModifierIndexOfRule(self.ruleId);
    return index >= 0 ? APFModifierRules()[index] : nil;
}

- (NSArray<UIView *> *)buildPanels {
    __weak typeof(self) weakSelf = self;
    _editor = [[APFJSONEditorView alloc] init];
    _editor.emptyHint = @"Đang chờ response mẫu từ app.\nThao tác trong app để app nhận response của URL này,\nhoặc dán JSON vào đây.";
    _editor.onChange = ^(__unused NSString *text) { [weakSelf markDirty]; };

    _sampleView = [[APFJSONEditorView alloc] init];
    _sampleView.editable = NO;
    _sampleView.emptyHint = @"Chưa có response mẫu.";
    _sampleMeta = [[UILabel alloc] init];
    _sampleMeta.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _sampleMeta.numberOfLines = 0;
    _sampleMeta.textColor = UIColor.secondaryLabelColor;
    UIButton *use = [UIButton buttonWithType:UIButtonTypeSystem];
    [use setTitle:@"⬇︎ Dùng mẫu này làm bản sửa" forState:UIControlStateNormal];
    use.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    use.backgroundColor = UIColor.tertiarySystemFillColor;
    use.layer.cornerRadius = 10;
    [use.heightAnchor constraintEqualToConstant:38].active = YES;
    [use addTarget:self action:@selector(useSampleTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *samplePanel = [[UIStackView alloc] initWithArrangedSubviews:@[_sampleMeta, use, _sampleView]];
    samplePanel.axis = UILayoutConstraintAxisVertical;
    samplePanel.spacing = 8;
    return @[_editor, samplePanel];
}

- (void)toolEditorDidLoad {
    self.title = @"Sửa response";
    [self addBottomButton:@"Lấy mẫu mới" primary:NO action:@selector(recaptureTapped)];
    [self addBottomButton:@"Gỡ bản sửa" primary:NO action:@selector(removeBodyTapped)];
    [self addBottomButton:@"Lưu & áp dụng" primary:YES action:@selector(saveTapped)];
    NSDictionary *rule = [self rule];
    if (APFModifierHasBody(rule)) [_editor setText:rule[@"body"] formatJSON:YES];
    else [self fillFromSampleIfPossible];
    _dirty = NO;
    [self renderSample];
    [self refreshState];
    __weak typeof(self) weakSelf = self;
    _observer = [[NSNotificationCenter defaultCenter] addObserverForName:APFResponseSampleDidChangeNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        APFResponseModifierEditorController *s = weakSelf;
        if (!s || ![note.userInfo[@"url"] isEqualToString:s.url]) return;
        if (!APFModifierHasBody([s rule]) && !s->_dirty) { [s fillFromSampleIfPossible]; s->_dirty = NO; }
        [s renderSample];
        [s refreshState];
    }];
    if (![[APFResponseSampleStore shared] sampleForURL:self.url]) [APFAgentToolBridge sendCommand:@{ @"type": @"json_capture", @"url": self.url }];
}

- (void)fillFromSampleIfPossible {
    NSDictionary *sample = [[APFResponseSampleStore shared] sampleForURL:self.url];
    if ([sample[@"body"] isKindOfClass:NSString.class]) [_editor setText:sample[@"body"] formatJSON:YES];
}

- (void)renderSample {
    NSDictionary *sample = [[APFResponseSampleStore shared] sampleForURL:self.url];
    if (!sample) { _sampleMeta.text = @"Chưa có response mẫu."; [_sampleView setText:@"" formatJSON:NO]; return; }
    NSString *error = [sample[@"error"] isKindOfClass:NSString.class] ? sample[@"error"] : nil;
    NSString *body = [sample[@"body"] isKindOfClass:NSString.class] ? sample[@"body"] : @"";
    _sampleMeta.text = error ?: [NSString stringWithFormat:@"HTTP %ld · %@ · %@ (response gốc, chưa bị sửa)", (long)[sample[@"status"] integerValue],
        [APFJSONTool clockText:sample[@"receivedAt"]], [APFJSONTool sizeText:[body lengthOfBytesUsingEncoding:NSUTF8StringEncoding]]];
    [_sampleView setText:body formatJSON:YES];
}

- (void)refreshState {
    NSDictionary *rule = [self rule];
    BOOL masterOn = [APFModifierConfig()[@"enabled"] boolValue];
    NSDictionary *sample = [[APFResponseSampleStore shared] sampleForURL:self.url];
    if (APFModifierHasBody(rule)) {
        BOOL active = masterOn && [rule[@"enabled"] boolValue];
        [self setStatus:(active ? @"🟢 Đang thay toàn bộ response của URL này bằng bản sửa." :
            @"⚪️ Đã lưu bản sửa nhưng đang tắt (công tắc tổng hoặc công tắc URL).") color:(active ? UIColor.systemGreenColor : UIColor.secondaryLabelColor) busy:NO];
    } else if (rule[@"fields"]) {
        [self setStatus:@"Rule kiểu cũ (sửa từng trường) đang chạy. Lưu bản sửa đầy đủ sẽ thay thế rule này." color:UIColor.systemOrangeColor busy:NO];
    } else if (sample) {
        [self setStatus:@"✓ Đã có response mẫu. Sửa toàn bộ nội dung rồi bấm “Lưu & áp dụng”." color:UIColor.systemGreenColor busy:NO];
    } else if (![APFAgentToolBridge isAttached]) {
        [self setStatus:@"Chưa Attach/Spawn Foody — chưa thể nhận response mẫu." color:UIColor.systemOrangeColor busy:NO];
    } else {
        [self setStatus:@"Đang chờ response mẫu — hãy thao tác trong app để app nhận response của đúng URL này." color:UIColor.systemOrangeColor busy:YES];
    }
}

- (void)useSampleTapped {
    NSDictionary *sample = [[APFResponseSampleStore shared] sampleForURL:self.url];
    if (![sample[@"body"] isKindOfClass:NSString.class]) { [self showAlert:@"Chưa có mẫu" message:@"App chưa nhận response nào của URL này."]; return; }
    [_editor setText:sample[@"body"] formatJSON:YES];
    _dirty = YES;
    [self showPanel:0];
}

- (void)recaptureTapped {
    if (![APFAgentToolBridge sendCommand:@{ @"type": @"json_capture", @"url": self.url }]) {
        [self showAlert:@"Không gửi được" message:@"Chưa Attach/Spawn Foody."];
        return;
    }
    [self setStatus:@"Đang chờ response gốc kế tiếp từ app…" color:UIColor.systemBlueColor busy:YES];
}

- (void)removeBodyTapped {
    if (!APFModifierHasBody([self rule]) && ![self rule][@"fields"]) { [self showAlert:@"Không có bản sửa" message:@"URL này chưa có bản sửa nào đang lưu."]; return; }
    __weak typeof(self) weakSelf = self;
    [self confirmTitle:@"Gỡ bản sửa?" message:@"Response của URL này sẽ được giữ nguyên như server trả về." actionTitle:@"Gỡ" destructive:YES handler:^{
        APFResponseModifierEditorController *s = weakSelf;
        if (!s) return;
        NSInteger index = APFModifierIndexOfRule(s.ruleId);
        if (index < 0) return;
        APFModifierUpdate(^(__unused NSMutableDictionary *config, NSMutableArray *rules) {
            NSMutableDictionary *rule = rules[index];
            [rule removeObjectForKey:@"body"];
            [rule removeObjectForKey:@"fields"];
        });
        [s refreshState];
    }];
}

- (void)saveTapped {
    [self.view endEditing:YES];
    NSString *text = _editor.text;
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) { [self showAlert:@"Nội dung trống" message:@"Hãy nhập response cần trả về, hoặc dùng “Gỡ bản sửa” để giữ response gốc."]; return; }
    BOOL jsonLike = [APFJSONTool looksLikeJSON:trimmed];
    NSString *body = text;
    if (jsonLike && ![APFJSONTool validationError:text]) {
        NSString *compact = [APFJSONTool reformat:text pretty:NO];
        if (compact) body = compact;
    }
    if ([body lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > APFModifierMaxBodyBytes) {
        [self showAlert:@"Quá lớn" message:@"Bản sửa lớn hơn 1 MB nên không thể lưu."];
        return;
    }
    __weak typeof(self) weakSelf = self;
    void (^commit)(void) = ^{ [weakSelf persistBody:body]; };
    void (^checkPick)(void) = ^{
        APFResponseModifierEditorController *s = weakSelf;
        if (!s) return;
        if ([APFJSONTool isPickURL:s.url]) {
            [s confirmTitle:@"Đây là endpoint PICK" message:@"Thay response PICK làm AutoPick hiểu sai kết quả nhận đơn thật (có thể báo thành công khi chưa nhận được đơn). Tiếp tục?"
                actionTitle:@"Vẫn lưu" destructive:YES handler:commit];
        } else commit();
    };
    NSString *error = jsonLike ? [APFJSONTool validationError:text] : nil;
    if (error || !jsonLike) {
        NSString *message = error ? [NSString stringWithFormat:@"JSON chưa hợp lệ: %@\n\nApp có thể lỗi khi đọc response. Vẫn lưu?", error]
                                  : @"Nội dung không phải JSON (không bắt đầu bằng { hoặc [). Vẫn lưu?";
        [self confirmTitle:@"Kiểm tra nội dung" message:message actionTitle:@"Vẫn lưu" destructive:YES handler:checkPick];
    } else checkPick();
}

- (void)persistBody:(NSString *)body {
    NSInteger index = APFModifierIndexOfRule(self.ruleId);
    if (index < 0) { [self showAlert:@"Không tìm thấy URL" message:@"Cấu hình của URL này đã bị xóa."]; return; }
    BOOL masterOn = [APFModifierConfig()[@"enabled"] boolValue];
    void (^save)(BOOL) = ^(BOOL enableMaster) {
        APFModifierUpdate(^(NSMutableDictionary *config, NSMutableArray *rules) {
            NSMutableDictionary *rule = rules[index];
            rule[@"body"] = body;
            rule[@"enabled"] = @YES;
            [rule removeObjectForKey:@"fields"];
            if (enableMaster) config[@"enabled"] = @YES;
        });
        self->_dirty = NO;
        [self refreshState];
    };
    if (masterOn) { save(NO); return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Công tắc tổng đang tắt"
        message:@"Bật JSON Response Modifier để bản sửa có hiệu lực ngay?" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Bật & áp dụng" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) { save(YES); }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Chỉ lưu" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) { save(NO); }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - List

@implementation APFJSONModifierController {
    id _observer;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)dealloc {
    if (_observer) [[NSNotificationCenter defaultCenter] removeObserver:_observer];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"JSON Response Modifier";
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    [APFResponseSampleStore shared];
    __weak typeof(self) weakSelf = self;
    _observer = [[NSNotificationCenter defaultCenter] addObserverForName:APFResponseSampleDidChangeNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) { [weakSelf.tableView reloadData]; }];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.navigationController.presentingViewController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
            target:self action:@selector(closeTapped)];
    }
    for (NSDictionary *rule in APFModifierRules()) {
        NSString *url = rule[@"url"];
        if (url.length && ![[APFResponseSampleStore shared] sampleForURL:url]) {
            [APFAgentToolBridge sendCommand:@{ @"type": @"json_capture", @"url": url }];
        }
    }
    [self.tableView reloadData];
}

- (void)closeTapped { [self dismissViewControllerAnimated:YES completion:nil]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 1;
    if (section == 1) return APFModifierRules().count ? (NSInteger)APFModifierRules().count : 1;
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 1 ? @"URL được sửa response" : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return @"Thêm URL → thao tác trong app để app nhận response → sửa toàn bộ response mẫu → Lưu & áp dụng. Mọi response của URL đó sau này đều bị thay trước khi app đọc; HTTP status và header giữ nguyên.";
    if (section == 2) return @"Khớp chính xác toàn bộ URL (gồm query), áp dụng cho mọi URL/endpoint trong tiến trình Foody. Vuốt trái một URL để xóa.";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    if (indexPath.section == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"Bật JSON Response Modifier";
        cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        cell.detailTextLabel.text = @"Công tắc tổng. Khi tắt, mọi response giữ nguyên.";
        cell.detailTextLabel.font = [UIFont systemFontOfSize:11];
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = [APFModifierConfig()[@"enabled"] boolValue];
        toggle.tag = -100;
        toggle.accessibilityIdentifier = @"jsonModifierEnabled";
        [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        return cell;
    }
    if (indexPath.section == 1) {
        NSArray *rules = APFModifierRules();
        if (!rules.count) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.text = @"Chưa có URL nào";
            cell.textLabel.textColor = UIColor.secondaryLabelColor;
            return cell;
        }
        NSDictionary *rule = rules[indexPath.row];
        BOOL on = [rule[@"enabled"] boolValue];
        cell.textLabel.text = rule[@"url"];
        cell.textLabel.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightMedium];
        cell.textLabel.numberOfLines = 3;
        cell.textLabel.lineBreakMode = NSLineBreakByCharWrapping;
        NSString *state;
        UIColor *color = UIColor.secondaryLabelColor;
        if (APFModifierHasBody(rule)) {
            NSUInteger bytes = [rule[@"body"] lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            state = on ? [NSString stringWithFormat:@"🟢 Đang thay response · %@", [APFJSONTool sizeText:bytes]] : @"⚪️ Có bản sửa · đang tắt";
            if (on) color = UIColor.systemGreenColor;
        } else if (rule[@"fields"]) {
            state = on ? @"Kiểu cũ · sửa từng trường (đang chạy)" : @"Kiểu cũ · sửa từng trường (tắt)";
        } else if ([[APFResponseSampleStore shared] sampleForURL:rule[@"url"]]) {
            state = @"✓ Đã có response mẫu · chạm để sửa";
            color = UIColor.systemBlueColor;
        } else {
            state = [APFAgentToolBridge isAttached] ? @"⏳ Đang chờ response mẫu từ app…" : @"Chưa attach";
            if ([APFAgentToolBridge isAttached]) color = UIColor.systemOrangeColor;
        }
        cell.detailTextLabel.text = state;
        cell.detailTextLabel.textColor = color;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = on;
        toggle.tag = indexPath.row;
        [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        return cell;
    }
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    cell.textLabel.textColor = UIColor.systemBlueColor;
    cell.textLabel.text = indexPath.row == 0 ? @"＋ Thêm URL" : @"＋ Chọn từ URL app vừa nhận";
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 1 && APFModifierRules().count > 0;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete || indexPath.section != 1 || indexPath.row >= (NSInteger)APFModifierRules().count) return;
    NSString *ruleId = APFModifierRules()[indexPath.row][@"id"];
    NSString *url = APFModifierRules()[indexPath.row][@"url"];
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"Xóa URL?"
        message:[NSString stringWithFormat:@"Bản sửa response của URL này sẽ bị xóa:\n%@", url] preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:@"Xóa" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *a) {
        NSInteger index = APFModifierIndexOfRule(ruleId);
        if (index < 0) return;
        APFModifierUpdate(^(__unused NSMutableDictionary *config, NSMutableArray *rules) { [rules removeObjectAtIndex:index]; });
        [weakSelf.tableView reloadData];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1 && indexPath.row < (NSInteger)APFModifierRules().count) {
        NSDictionary *rule = APFModifierRules()[indexPath.row];
        APFResponseModifierEditorController *editor = [[APFResponseModifierEditorController alloc] init];
        editor.ruleId = rule[@"id"];
        editor.url = rule[@"url"];
        [self.navigationController pushViewController:editor animated:YES];
    } else if (indexPath.section == 2 && indexPath.row == 0) {
        [self promptForURL];
    } else if (indexPath.section == 2 && indexPath.row == 1) {
        __weak typeof(self) weakSelf = self;
        APFRecentURLPicker *picker = [[APFRecentURLPicker alloc] initWithKind:@"response" onSelect:^(NSString *url) { [weakSelf addURL:url]; }];
        [self.navigationController pushViewController:picker animated:YES];
    }
}

- (void)switchChanged:(UISwitch *)sender {
    if (sender.tag == -100) {
        BOOL on = sender.on;
        APFModifierUpdate(^(NSMutableDictionary *config, __unused NSMutableArray *rules) { config[@"enabled"] = @(on); });
    } else {
        NSInteger index = sender.tag;
        if (index < 0 || index >= (NSInteger)APFModifierRules().count) return;
        BOOL on = sender.on;
        APFModifierUpdate(^(__unused NSMutableDictionary *config, NSMutableArray *rules) { rules[index][@"enabled"] = @(on); });
    }
    [self.tableView reloadData];
}

- (void)promptForURL {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Thêm URL"
        message:@"Nhập URL đầy đủ, khớp chính xác từng ký tự (gồm query). Sau đó thao tác trong app để app nhận response của URL này."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"https://example.com/api/orders?page=1";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Thêm" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        [weakSelf addURL:[alert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)addURL:(NSString *)value {
    NSString *url = [value isKindOfClass:NSString.class] ? [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
    NSString *problem = nil;
    if (![APFJSONTool isValidHTTPURL:url]) problem = @"URL không hợp lệ. Hãy nhập URL đầy đủ bắt đầu bằng http:// hoặc https://.";
    else for (NSDictionary *rule in APFModifierRules()) if ([rule[@"url"] isEqualToString:url]) problem = @"URL này đã có trong danh sách.";
    if (problem) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Không thêm được" message:problem preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    NSString *ruleId = [[NSUUID UUID] UUIDString];
    APFModifierUpdate(^(__unused NSMutableDictionary *config, NSMutableArray *rules) {
        [rules addObject:[@{ @"id": ruleId, @"url": url, @"enabled": @YES } mutableCopy]];
    });
    [self.tableView reloadData];
    [APFAgentToolBridge sendCommand:@{ @"type": @"json_capture", @"url": url }];
}

@end

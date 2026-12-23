// busic: a YouTube Music player behind a menu bar icon.
// Search, radio and audio streams come from YouTube's own API, and AVPlayer plays them.
#import <AVFoundation/AVFoundation.h>
#import <Cocoa/Cocoa.h>
#import <MediaPlayer/MediaPlayer.h>
#import <ServiceManagement/ServiceManagement.h>

typedef NSDictionary<NSString *, NSString *> Track;  // id, title, artist, art

static NSColor *Red(void) { return [NSColor colorWithSRGBRed:0.90 green:0.09 blue:0.20 alpha:1]; }

#pragma mark - YouTube Music

static void Find(id node, NSString *key, NSMutableArray *found) {
  if ([node isKindOfClass:NSDictionary.class]) {
    [(NSDictionary *)node enumerateKeysAndObjectsUsingBlock:^(NSString *k, id value, BOOL *stop) {
      if ([k isEqual:key]) [found addObject:value];
      else Find(value, key, found);
    }];
  } else if ([node isKindOfClass:NSArray.class]) {
    for (id child in node) Find(child, key, found);
  }
}

static NSString *Text(id node) {
  NSMutableArray *runs = [NSMutableArray new];
  Find(node, @"runs", runs);
  NSArray *parts = [runs.firstObject valueForKey:@"text"];
  return [parts componentsJoinedByString:@""] ?: @"";
}

static Track *MakeTrack(id video, id title, id byline, id thumbnail) {
  if (![video isKindOfClass:NSString.class]) return nil;
  NSMutableArray *art = [NSMutableArray new];
  Find(thumbnail, @"thumbnails", art);
  NSString *url = [[art.firstObject lastObject] valueForKey:@"url"] ?: @"";
  return @{@"id" : video, @"title" : Text(title), @"art" : url,
           @"artist" : [Text(byline) componentsSeparatedByString:@" • "].firstObject};
}

static NSString *visitor;  // YouTube names us in every answer, and gives no audio to callers without a name

static void Post(NSString *what, NSDictionary *client, NSString *agent, NSDictionary *body, void (^done)(id json)) {
  NSMutableDictionary *named = [client mutableCopy], *full = [body mutableCopy];
  if (visitor) [named setObject:visitor forKey:@"visitorData"];
  [full setObject:@{@"client" : named} forKey:@"context"];
  NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://music.youtube.com/youtubei/v1/%@?prettyPrint=false", what]];
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
  request.HTTPMethod = @"POST";
  request.HTTPBody = [NSJSONSerialization dataWithJSONObject:full options:0 error:nil];
  [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  [request setValue:@"https://music.youtube.com" forHTTPHeaderField:@"Origin"];
  if (agent) [request setValue:agent forHTTPHeaderField:@"User-Agent"];
  [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!visitor) visitor = [json valueForKeyPath:@"responseContext.visitorData"];
      done(json);
    });
  }] resume];
}

static NSDictionary *Web(void) { return @{@"clientName" : @"WEB_REMIX", @"clientVersion" : @"1.20261215.01.00", @"hl" : @"en"}; }

static void Ask(NSString *what, NSDictionary *body, void (^done)(NSArray<Track *> *)) {
  Post(what, Web(), nil, body, ^(id json) {
    NSMutableArray *rows = [NSMutableArray new], *tracks = [NSMutableArray new];
    Find(json, @"musicResponsiveListItemRenderer", rows);  // search
    for (NSDictionary *row in rows) {
      NSArray *columns = row[@"flexColumns"];
      if (columns.count < 2) continue;
      Track *t = MakeTrack([row valueForKeyPath:@"playlistItemData.videoId"], columns[0], columns[1], row[@"thumbnail"]);
      if (t) [tracks addObject:t];
    }
    [rows removeAllObjects];
    Find(json, @"playlistPanelVideoRenderer", rows);  // radio
    for (NSDictionary *row in rows) {
      Track *t = MakeTrack(row[@"videoId"], row[@"title"], row[@"longBylineText"], row[@"thumbnail"]);
      if (t && ![[tracks valueForKey:@"id"] containsObject:t[@"id"]]) [tracks addObject:t];
    }
    done(tracks);
  });
}

// The Vision Pro app is the one client that still gets a plain stream the system can play.
static void Stream(NSString *video, void (^done)(NSURL *)) {
  if (!visitor) return Post(@"visitor_id", Web(), nil, @{}, ^(id json) { visitor ? Stream(video, done) : done(nil); });
  NSDictionary *client = @{@"clientName" : @"VISIONOS", @"clientVersion" : @"0.1", @"deviceMake" : @"Apple", @"deviceModel" : @"RealityDevice14,1",
                           @"osName" : @"visionOS", @"osVersion" : @"1.3.21O771", @"hl" : @"en"};
  NSString *agent = @"com.google.visionos.youtube/0.1 (RealityDevice14,1; U; CPU visionOS 1_3 like Mac OS X;)";
  Post(@"player", client, agent, @{@"videoId" : video, @"contentCheckOk" : @YES, @"racyCheckOk" : @YES}, ^(id json) {
    NSString *all = [json valueForKeyPath:@"streamingData.hlsManifestUrl"];
    NSURL *url = all ? [NSURL URLWithString:all] : nil;
    if (!url) return done(nil);
    [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
      // The list also has video. Take the better sound on its own, or the other one, or everything.
      NSString *list = [[NSString alloc] initWithData:data ?: NSData.data encoding:NSUTF8StringEncoding];
      NSURL *best = url;
      for (NSString *kind in @[ @"234", @"233" ]) {
        NSRange found = [list rangeOfString:[NSString stringWithFormat:@"https://[^\"]+/itag/%@/[^\"]+", kind] options:NSRegularExpressionSearch];
        if (found.location == NSNotFound) continue;
        best = [NSURL URLWithString:[list substringWithRange:found]];
        break;
      }
      dispatch_async(dispatch_get_main_queue(), ^{ done(best); });
    }] resume];
  });
}

#pragma mark - App

@interface Busic : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@end

@implementation Busic {
  NSStatusItem *_item;
  NSPopover *_popover;
  NSSearchField *_search;
  NSTableView *_table;
  NSTextField *_title, *_artist;
  NSImageView *_art;
  NSButton *_play;
  NSSlider *_progress;
  AVPlayer *_player;
  NSArray<Track *> *_queue, *_results;  // _results is nil unless a search is open
  NSInteger _index;
  NSMutableDictionary<NSString *, NSURL *> *_links;
  NSMutableDictionary<NSString *, NSDate *> *_linkTimes;
  NSString *_retried;
}

static NSImage *Drop(void) {
  NSImage *image = [NSImage imageWithSize:NSMakeSize(18, 18) flipped:NO drawingHandler:^BOOL(NSRect r) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(9, 17)];
    [p curveToPoint:NSMakePoint(15, 6.8) controlPoint1:NSMakePoint(10.4, 13.6) controlPoint2:NSMakePoint(15, 10.9)];
    [p curveToPoint:NSMakePoint(9, 1) controlPoint1:NSMakePoint(15, 3.6) controlPoint2:NSMakePoint(12.3, 1)];
    [p curveToPoint:NSMakePoint(3, 6.8) controlPoint1:NSMakePoint(5.7, 1) controlPoint2:NSMakePoint(3, 3.6)];
    [p curveToPoint:NSMakePoint(9, 17) controlPoint1:NSMakePoint(3, 10.9) controlPoint2:NSMakePoint(7.6, 13.6)];
    [p moveToPoint:NSMakePoint(7.3, 9.6)];
    [p lineToPoint:NSMakePoint(7.3, 4)];
    [p lineToPoint:NSMakePoint(12, 6.8)];
    [p closePath];
    p.windingRule = NSWindingRuleEvenOdd;
    [p fill];
    return YES;
  }];
  image.template = YES;
  return image;
}

static NSTextField *Label(CGFloat size, NSColor *color) {
  NSTextField *label = [NSTextField labelWithString:@""];
  label.font = [NSFont systemFontOfSize:size];
  label.textColor = color;
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  [label setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  return label;
}

- (NSButton *)button:(NSString *)symbol size:(CGFloat)size action:(SEL)action label:(NSString *)label {
  NSImage *image = [[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label]
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightRegular]];
  NSButton *button = [NSButton buttonWithImage:image target:self action:action];
  button.bordered = NO;
  button.contentTintColor = NSColor.whiteColor;
  button.refusesFirstResponder = YES;
  [button.widthAnchor constraintEqualToConstant:30].active = YES;
  return button;
}

- (NSView *)layout {
  _search = [NSSearchField new];
  _search.placeholderString = @"Search";
  _search.delegate = self;
  _search.focusRingType = NSFocusRingTypeNone;
  _search.controlSize = NSControlSizeLarge;

  _table = [NSTableView new];
  [_table addTableColumn:[NSTableColumn new]];
  _table.headerView = nil;
  _table.rowHeight = 42;
  _table.backgroundColor = NSColor.clearColor;
  _table.style = NSTableViewStylePlain;
  _table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
  _table.intercellSpacing = NSZeroSize;
  _table.dataSource = self;
  _table.delegate = self;
  _table.target = self;
  _table.action = @selector(pick);
  NSScrollView *scroll = [NSScrollView new];
  scroll.documentView = _table;
  scroll.drawsBackground = NO;
  scroll.hasVerticalScroller = YES;
  scroll.scrollerStyle = NSScrollerStyleOverlay;

  _art = [NSImageView new];
  _art.wantsLayer = YES;
  _art.layer.cornerRadius = 4;
  _art.layer.masksToBounds = YES;
  _art.imageScaling = NSImageScaleProportionallyUpOrDown;
  [_art.widthAnchor constraintEqualToConstant:40].active = YES;
  [_art.heightAnchor constraintEqualToConstant:40].active = YES;
  _title = Label(13, NSColor.whiteColor);
  _artist = Label(11, NSColor.secondaryLabelColor);
  NSStackView *names = [NSStackView stackViewWithViews:@[ _title, _artist ]];
  names.orientation = NSUserInterfaceLayoutOrientationVertical;
  names.alignment = NSLayoutAttributeLeading;
  names.spacing = 1;
  [names setHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  _play = [self button:@"play.fill" size:18 action:@selector(toggle) label:@"Play"];
  NSStackView *now = [NSStackView stackViewWithViews:@[
    _art, names, [self button:@"backward.fill" size:12 action:@selector(previous) label:@"Previous"], _play,
    [self button:@"forward.fill" size:12 action:@selector(next) label:@"Next"]
  ]];
  now.spacing = 2;
  [now setCustomSpacing:10 afterView:_art];

  _progress = [NSSlider sliderWithValue:0 minValue:0 maxValue:1 target:self action:@selector(seek)];
  _progress.controlSize = NSControlSizeMini;
  _progress.trackFillColor = Red();
  _progress.refusesFirstResponder = YES;

  NSStackView *all = [NSStackView stackViewWithViews:@[ _search, scroll, _progress, now ]];
  all.orientation = NSUserInterfaceLayoutOrientationVertical;
  all.spacing = 10;
  all.edgeInsets = NSEdgeInsetsMake(12, 12, 12, 12);
  for (NSView *v in all.arrangedSubviews) [v.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-24].active = YES;
  [all.widthAnchor constraintEqualToConstant:300].active = YES;
  [all.heightAnchor constraintEqualToConstant:440].active = YES;
  all.wantsLayer = YES;
  all.layer.backgroundColor = NSColor.blackColor.CGColor;
  return all;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
  // Copy and paste in the search field come from the Edit menu, even when no menu bar shows.
  NSMenu *bar = [NSMenu new], *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
  [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
  [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
  [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
  [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
  [bar addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = [NSMenu new];
  [bar addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = edit;
  NSApp.mainMenu = bar;

  _links = [NSMutableDictionary new];
  _linkTimes = [NSMutableDictionary new];
  _queue = [NSUserDefaults.standardUserDefaults arrayForKey:@"queue"] ?: @[];
  _index = MIN([NSUserDefaults.standardUserDefaults integerForKey:@"index"], MAX((NSInteger)_queue.count - 1, 0));
  _player = [AVPlayer new];
  _player.audiovisualBackgroundPlaybackPolicy = AVPlayerAudiovisualBackgroundPlaybackPolicyContinuesIfPossible;

  NSViewController *controller = [NSViewController new];
  controller.view = [self layout];
  _popover = [NSPopover new];
  _popover.contentViewController = controller;
  _popover.behavior = NSPopoverBehaviorTransient;
  _popover.animates = NO;
  _popover.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

  _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
  _item.button.image = Drop();
  _item.button.toolTip = @"busic";
  _item.button.action = @selector(click:);
  _item.button.target = self;
  [_item.button sendActionOn:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown];

  __weak Busic *me = self;
  [_player addPeriodicTimeObserverForInterval:CMTimeMake(1, 2) queue:dispatch_get_main_queue() usingBlock:^(CMTime t) { [me tick]; }];
  [_player addObserver:self forKeyPath:@"timeControlStatus" options:0 context:nil];
  [_player addObserver:self forKeyPath:@"currentItem.status" options:0 context:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(next) name:AVPlayerItemDidPlayToEndTimeNotification object:nil];

  MPRemoteCommandCenter *keys = MPRemoteCommandCenter.sharedCommandCenter;
  MPRemoteCommandHandlerStatus (^ok)(void (^)(void)) = ^(void (^act)(void)) { act(); return MPRemoteCommandHandlerStatusSuccess; };
  [keys.togglePlayPauseCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { return ok(^{ [me toggle]; }); }];
  [keys.playCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { return ok(^{ [me toggle]; }); }];
  [keys.pauseCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { return ok(^{ [me toggle]; }); }];
  [keys.nextTrackCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { return ok(^{ [me next]; }); }];
  [keys.previousTrackCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { return ok(^{ [me previous]; }); }];

  [self show];
#ifdef TEST
  [self test];
#endif
}

- (void)click:(NSStatusBarButton *)button {
  if (NSApp.currentEvent.type == NSEventTypeRightMouseDown) {
    NSMenu *menu = [NSMenu new];
    NSMenuItem *login = [menu addItemWithTitle:@"Open at login" action:@selector(openAtLogin) keyEquivalent:@""];
    login.target = self;
    login.state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled;
    [menu addItemWithTitle:@"Quit busic" action:@selector(terminate:) keyEquivalent:@""];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, button.bounds.size.height + 5) inView:button];
  } else if (_popover.shown) {
    [_popover close];
  } else {
    [_popover showRelativeToRect:button.bounds ofView:button preferredEdge:NSRectEdgeMinY];
    [NSApp activateIgnoringOtherApps:YES];
    [_popover.contentViewController.view.window makeKeyWindow];
    [_search becomeFirstResponder];
  }
}

- (void)openAtLogin {
  SMAppService *me = SMAppService.mainAppService;
  if (me.status == SMAppServiceStatusEnabled) [me unregisterAndReturnError:nil];
  else [me registerAndReturnError:nil];
}

#pragma mark - Playing

- (Track *)current { return _index < (NSInteger)_queue.count ? _queue[_index] : nil; }

// Links work for about six hours.
- (void)link:(NSString *)video then:(void (^)(NSURL *))done {
  if (_links[video] && -_linkTimes[video].timeIntervalSinceNow < 4 * 3600) return done(_links[video]);
  Stream(video, ^(NSURL *url) {
    self->_links[video] = url;
    self->_linkTimes[video] = NSDate.date;
    done(url);
  });
}

- (void)start {
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(next) object:nil];
  Track *track = self.current;
  if (!track) return;
  [_player replaceCurrentItemWithPlayerItem:nil];
  [self show];
  [NSUserDefaults.standardUserDefaults setObject:_queue forKey:@"queue"];
  [NSUserDefaults.standardUserDefaults setInteger:_index forKey:@"index"];
  [self link:track[@"id"] then:^(NSURL *url) {
    if (self.current != track) return;  // something else was picked meanwhile
    if (!url) {
      self->_artist.stringValue = @"Can't play this one";
      return [self performSelector:@selector(next) withObject:nil afterDelay:1];
    }
    [self->_player replaceCurrentItemWithPlayerItem:[AVPlayerItem playerItemWithURL:url]];
    [self->_player play];
    if (self->_index + 1 < (NSInteger)self->_queue.count) [self link:self->_queue[self->_index + 1][@"id"] then:^(NSURL *u) {}];
  }];
}

- (void)toggle {
  if (!_player.currentItem) [self start];
  else if (_player.timeControlStatus == AVPlayerTimeControlStatusPaused) [_player play];
  else [_player pause];
}

- (void)next {
  if (_index + 1 >= (NSInteger)_queue.count) return;
  _index++;
  [self start];
  if (_index + 3 > (NSInteger)_queue.count) [self radio];
}

- (void)previous {
  if (CMTimeGetSeconds(_player.currentTime) > 4 || _index == 0) return [_player seekToTime:kCMTimeZero];
  _index--;
  [self start];
}

- (void)seek {
  CMTime length = _player.currentItem.duration;
  if (CMTIME_IS_NUMERIC(length)) [_player seekToTime:CMTimeMultiplyByFloat64(length, _progress.doubleValue)];
}

// Fills up what comes after the last song with songs like it.
- (void)radio {
  Track *seed = _queue.lastObject;
  Ask(@"next", @{@"videoId" : seed[@"id"], @"playlistId" : [@"RDAMVM" stringByAppendingString:seed[@"id"]], @"isAudioOnly" : @YES}, ^(NSArray<Track *> *more) {
    if (self->_queue.lastObject != seed) return;
    NSArray *have = [self->_queue valueForKey:@"id"];
    NSPredicate *fresh = [NSPredicate predicateWithBlock:^BOOL(Track *t, NSDictionary *b) { return ![have containsObject:t[@"id"]]; }];
    self->_queue = [self->_queue arrayByAddingObjectsFromArray:[more filteredArrayUsingPredicate:fresh]];
    [NSUserDefaults.standardUserDefaults setObject:self->_queue forKey:@"queue"];
    [self->_table reloadData];
    if (self->_index + 1 < (NSInteger)self->_queue.count) [self link:self->_queue[self->_index + 1][@"id"] then:^(NSURL *u) {}];
  });
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
  dispatch_async(dispatch_get_main_queue(), ^{
    BOOL paused = self->_player.timeControlStatus == AVPlayerTimeControlStatusPaused;
    self->_play.image = [[NSImage imageWithSystemSymbolName:paused ? @"play.fill" : @"pause.fill" accessibilityDescription:paused ? @"Play" : @"Pause"]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:18 weight:NSFontWeightRegular]];
    [self announce];
    // A link that went bad gets one new try, then the next song.
    if (self->_player.currentItem.status == AVPlayerItemStatusFailed) {
      NSString *video = self.current[@"id"];
      [self->_player replaceCurrentItemWithPlayerItem:nil];
      if ([self->_retried isEqual:video]) return [self next];
      self->_retried = video;
      [self->_links removeObjectForKey:video];
      [self start];
    }
  });
}

#pragma mark - Showing

- (void)tick {
  double length = CMTimeGetSeconds(_player.currentItem.duration);
  if (length > 0 && !(NSEvent.pressedMouseButtons & 1)) _progress.doubleValue = CMTimeGetSeconds(_player.currentTime) / length;
}

- (void)announce {
  Track *track = self.current;
  if (!track) return;
  MPNowPlayingInfoCenter *center = MPNowPlayingInfoCenter.defaultCenter;
  double length = CMTimeGetSeconds(_player.currentItem.duration);
  NSMutableDictionary *info = [@{MPMediaItemPropertyTitle : track[@"title"], MPMediaItemPropertyArtist : track[@"artist"],
    MPNowPlayingInfoPropertyElapsedPlaybackTime : @(CMTimeGetSeconds(_player.currentTime)), MPNowPlayingInfoPropertyPlaybackRate : @(_player.rate)} mutableCopy];
  if (length > 0) info[MPMediaItemPropertyPlaybackDuration] = @(length);
  NSImage *art = _art.image;
  if (art) info[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:art.size requestHandler:^(CGSize s) { return art; }];
  center.nowPlayingInfo = info;
  center.playbackState = _player.timeControlStatus == AVPlayerTimeControlStatusPaused ? MPNowPlayingPlaybackStatePaused : MPNowPlayingPlaybackStatePlaying;
}

- (void)show {
  Track *track = self.current;
  _title.stringValue = track[@"title"] ?: @"";
  _artist.stringValue = track[@"artist"] ?: @"";
  _progress.doubleValue = 0;
  _progress.enabled = track != nil;
  _art.image = nil;
  [_table reloadData];
  if (track && !_results) [_table scrollRowToVisible:_index];
  if (!track) return;
  NSString *big = [track[@"art"] stringByReplacingOccurrencesOfString:@"=w[0-9]+-h[0-9]+" withString:@"=w240-h240" options:NSRegularExpressionSearch range:NSMakeRange(0, track[@"art"].length)];
  NSURL *url = [NSURL URLWithString:big];
  if (!url) return;
  [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
    NSImage *image = data ? [[NSImage alloc] initWithData:data] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self.current != track) return;
      self->_art.image = image;
      [self announce];
    });
  }] resume];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return (_results ?: _queue).count; }

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
  NSStackView *cell = [table makeViewWithIdentifier:@"row" owner:nil];
  if (!cell) {
    cell = [NSStackView stackViewWithViews:@[ Label(13, NSColor.whiteColor), Label(11, NSColor.secondaryLabelColor) ]];
    cell.identifier = @"row";
    cell.orientation = NSUserInterfaceLayoutOrientationVertical;
    cell.alignment = NSLayoutAttributeLeading;
    cell.spacing = 1;
  }
  Track *track = (_results ?: _queue)[row];
  NSTextField *title = (NSTextField *)cell.views[0], *artist = (NSTextField *)cell.views[1];
  title.stringValue = track[@"title"];
  artist.stringValue = track[@"artist"];
  title.textColor = !_results && row == _index ? Red() : NSColor.whiteColor;
  return cell;
}

#pragma mark - Searching

- (void)controlTextDidChange:(NSNotification *)note {
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(find) object:nil];
  if (_search.stringValue.length) return [self performSelector:@selector(find) withObject:nil afterDelay:0.25];
  _results = nil;
  [self->_table reloadData];
  if (self.current) [_table scrollRowToVisible:_index];
}

- (void)find {
  NSString *query = _search.stringValue;
  // params asks for songs only
  Ask(@"search", @{@"query" : query, @"params" : @"EgWKAQIIAWoKEAkQBRAKEAMQBA=="}, ^(NSArray<Track *> *found) {
    if (![self->_search.stringValue isEqual:query]) return;
    self->_results = found;
    [self->_table reloadData];
    [self->_table scrollRowToVisible:0];
  });
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
  if (command == @selector(insertNewline:) && _results.count) [self choose:0];
  else if (command == @selector(cancelOperation:) && !_search.stringValue.length) [_popover close];
  else return NO;
  return YES;
}

- (void)pick {
  if (_table.clickedRow >= 0) [self choose:_table.clickedRow];
}

// A search result starts a radio from that song; a song in the queue just plays.
- (void)choose:(NSInteger)row {
  if (_results) {
    _queue = @[ _results[row] ];
    _results = nil;
    _index = 0;
    _search.stringValue = @"";
    [self start];
    [self radio];
  } else {
    _index = row;
    [self start];
  }
}

#ifdef TEST
#include "test.inc"
#endif
@end

int main(void) {
  @autoreleasepool {
    Busic *busic = [Busic new];
    NSApplication *app = NSApplication.sharedApplication;
    app.activationPolicy = NSApplicationActivationPolicyAccessory;
    app.delegate = busic;
    [app run];
  }
}

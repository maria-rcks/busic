// busic: a YouTube Music player behind a menu bar icon.
// Search, radio and audio streams come from YouTube's own API, and AVPlayer plays them.
#import <AVFoundation/AVFoundation.h>
#import <Cocoa/Cocoa.h>
#import <MediaPlayer/MediaPlayer.h>
#import <ServiceManagement/ServiceManagement.h>
#ifdef BUSIC_BLOOD
#include "busic.h"
#endif

typedef NSDictionary<NSString *, NSString *> Track;  // id, title, artist, art. A playlist has the same, a heading only a title.
typedef NS_ENUM(NSInteger, Mode) { Queue, Search, Lists, List };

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
  if (!parts) Find(node, @"simpleText", runs);
  return [parts componentsJoinedByString:@""] ?: runs.firstObject ?: @"";
}

static Track *MakeTrack(id video, id title, id byline, id thumbnail) {
  if (![video isKindOfClass:NSString.class]) return nil;
  NSMutableArray *art = [NSMutableArray new];
  Find(thumbnail, @"thumbnails", art);
  NSDictionary *pick = [art.firstObject lastObject];  // they go from small to large
  for (NSDictionary *one in [art.firstObject reverseObjectEnumerator])
    if ([one[@"width"] intValue] >= 160) pick = one;
  NSString *url = pick[@"url"] ?: @"";
  return @{@"id" : video, @"title" : Text(title), @"art" : url,
           @"artist" : [Text(byline) componentsSeparatedByString:@" • "].firstObject};
}

static NSString *visitor;  // YouTube names us in every answer, and gives no audio to callers without a name

// Without cookies: with those of a signed-in answer, YouTube refuses the audio.
static NSURLSession *Net(void) {
  static NSURLSession *net;
  if (net) return net;
  NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
  config.HTTPCookieStorage = nil;
  return net = [NSURLSession sessionWithConfiguration:config];
}

static void Send(NSString *address, NSDictionary *body, NSDictionary<NSString *, NSString *> *headers, void (^done)(id json)) {
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address]];
  request.HTTPMethod = @"POST";
  request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
  request.allHTTPHeaderFields = headers;
  [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  [[Net() dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{ done(json); });
  }] resume];
}

static void Post(NSString *what, NSDictionary *client, NSString *agent, NSDictionary *body, void (^done)(id json)) {
  NSMutableDictionary *named = [client mutableCopy], *full = [body mutableCopy];
  if (visitor) [named setObject:visitor forKey:@"visitorData"];
  [full setObject:@{@"client" : named} forKey:@"context"];
  NSString *address = [NSString stringWithFormat:@"https://music.youtube.com/youtubei/v1/%@?prettyPrint=false", what];
  Send(address, full, agent ? @{@"User-Agent" : agent} : @{@"Origin" : @"https://music.youtube.com"}, ^(id json) {
    if (!visitor) visitor = [json valueForKeyPath:@"responseContext.visitorData"];
    done(json);
  });
}

#pragma mark - Login

// busic signs in the way a TV does: it shows a code, and you allow it in your own browser. These two
// name YouTube's TV app and are in its public page. They aren't secret, and nothing else may use a code.
static NSDictionary *TV(void) {
  return @{@"client_id" : @"861556708454-d6dlm3lh05idd8npek18k6be8ba3oc68.apps.googleusercontent.com", @"client_secret" : @"SboVhoG9s0rNafixCSGGKXAT"};
}

static NSString *pass;  // good until passEnds, then the login gets a new one
static NSDate *passEnds;

static NSString *Login(void) { return [NSUserDefaults.standardUserDefaults stringForKey:@"login"]; }

static void Token(NSString *grant, NSString *key, NSString *value, void (^done)(NSString *error)) {
  NSMutableDictionary *body = [TV() mutableCopy];
  [body addEntriesFromDictionary:@{@"grant_type" : grant, key : value}];
  Send(@"https://www.youtube.com/o/oauth2/token", body, @{}, ^(id json) {
    pass = [json valueForKey:@"access_token"];
    passEnds = [NSDate dateWithTimeIntervalSinceNow:[[json valueForKey:@"expires_in"] doubleValue] - 60];
    NSString *login = [json valueForKey:@"refresh_token"];
    if (login) [NSUserDefaults.standardUserDefaults setObject:login forKey:@"login"];
    done(pass ? nil : [json valueForKey:@"error"] ?: @"offline");
  });
}

// Asks as the account. Only the TV app's own questions are allowed with a TV's login.
static void Mine(NSString *what, NSDictionary *body, void (^done)(id json)) {
  if (!pass || passEnds.timeIntervalSinceNow < 0) {
    if (!Login()) return done(nil);
    return Token(@"refresh_token", @"refresh_token", Login(), ^(NSString *error) {
      if ([error isEqual:@"invalid_grant"]) [NSUserDefaults.standardUserDefaults removeObjectForKey:@"login"];
      error ? done(nil) : Mine(what, body, done);
    });
  }
  NSMutableDictionary *full = [body mutableCopy];
  [full setObject:@{@"client" : @{@"clientName" : @"TVHTML5", @"clientVersion" : @"7.20261220.19.00", @"hl" : @"en"}} forKey:@"context"];
  Send([NSString stringWithFormat:@"https://www.youtube.com/youtubei/v1/%@?prettyPrint=false", what], full, @{@"Authorization" : [@"Bearer " stringByAppendingString:pass]}, done);
}

#pragma mark - Songs

static NSDictionary *Web(void) { return @{@"clientName" : @"WEB_REMIX", @"clientVersion" : @"1.20261215.01.00", @"hl" : @"en"}; }

static Track *Tile(NSDictionary *tile, id what) {
  NSDictionary *about = [tile valueForKeyPath:@"metadata.tileMetadataRenderer"];
  return MakeTrack(what, about[@"title"], [about[@"lines"] firstObject], tile[@"header"]);
}

static NSArray<Track *> *Tracks(id json) {
    NSMutableArray *rows = [NSMutableArray new], *tracks = [NSMutableArray new];
    Find(json, @"musicResponsiveListItemRenderer", rows);  // search and playlists
    for (NSDictionary *row in rows) {
      NSArray *columns = row[@"flexColumns"];
      if (columns.count < 2) continue;
      Track *t = MakeTrack([row valueForKeyPath:@"playlistItemData.videoId"], columns[0], columns[1], row[@"thumbnail"]);
      if (t) [tracks addObject:t];
    }
    [rows removeAllObjects];
    Find(json, @"tileRenderer", rows);  // what a TV gets
    for (NSDictionary *row in rows) {
      Track *t = Tile(row, [row valueForKeyPath:@"onSelectCommand.watchEndpoint.videoId"]);
      if (t) [tracks addObject:t];
    }
    [rows removeAllObjects];
    Find(json, @"playlistPanelVideoRenderer", rows);  // radio
    for (NSDictionary *row in rows) {
      Track *t = MakeTrack(row[@"videoId"], row[@"title"], row[@"longBylineText"], row[@"thumbnail"]);
      if (t && ![[tracks valueForKey:@"id"] containsObject:t[@"id"]]) [tracks addObject:t];
    }
    return tracks;
}

static void Ask(NSString *what, NSDictionary *body, void (^done)(NSArray<Track *> *)) {
  Post(what, Web(), nil, body, ^(id json) { done(Tracks(json)); });
}

// The page's own link to its next part. The shelves in it have such links too.
static NSString *Next(id json) {
  for (NSString *key in @[ @"sectionListRenderer", @"sectionListContinuation", @"playlistVideoListRenderer", @"playlistVideoListContinuation" ]) {
    NSMutableArray *parts = [NSMutableArray new];
    Find(json, key, parts);
    for (NSDictionary *part in parts) {
      NSString *more = [[part[@"continuations"] firstObject] valueForKeyPath:@"nextContinuationData.continuation"];
      if (more) return more;
    }
  }
  return nil;
}

// The playlists, albums and mixes among some tiles. A mix that only exists as a radio is "MIX VIDEO".
static NSArray<Track *> *Collections(id json) {
  NSMutableArray *tiles = [NSMutableArray new], *lists = [NSMutableArray new];
  Find(json, @"tileRenderer", tiles);
  for (NSDictionary *tile in tiles) {
    if (![tile[@"contentType"] isEqual:@"TILE_CONTENT_TYPE_PLAYLIST"]) continue;
    NSString *where = [tile valueForKeyPath:@"onSelectCommand.browseEndpoint.browseId"];
    NSDictionary *watch = [tile valueForKeyPath:@"onSelectCommand.watchEndpoint"];
    if (!where && watch[@"playlistId"] && watch[@"videoId"]) where = [NSString stringWithFormat:@"%@ %@", watch[@"playlistId"], watch[@"videoId"]];
    Track *list = Tile(tile, where);
    if (list) [lists addObject:list];
  }
  return lists;
}

// YouTube's shelves of playlists, each under its own heading. The personal mixes go first.
static void Shelves(NSDictionary *body, int pages, NSArray<Track *> *mixes, NSArray<Track *> *others, void (^done)(NSArray<Track *> *)) {
  Mine(@"browse", body, ^(id json) {
    NSMutableArray *shelves = [NSMutableArray new], *first = [mixes mutableCopy], *rest = [others mutableCopy];
    Find(json, @"shelfRenderer", shelves);
    for (NSDictionary *shelf in shelves) {
      NSMutableArray *tiles = [NSMutableArray new], *titles = [NSMutableArray new];
      Find(shelf, @"tileRenderer", tiles);
      Find(shelf[@"headerRenderer"], @"title", titles);
      NSArray<Track *> *lists = Collections(shelf);
      if (!titles.count || lists.count * 2 <= tiles.count) continue;
      NSMutableArray *to = [lists[0][@"id"] hasPrefix:@"VLRDTMAK"] ? first : rest;
      [to addObject:@{@"id" : @"", @"title" : Text(titles[0]), @"artist" : @"", @"art" : @""}];
      [to addObjectsFromArray:lists];
    }
    NSString *more = Next(json);
    if (more && pages > 1) Shelves(@{@"continuation" : more}, pages - 1, first, rest, done);
    else done([first arrayByAddingObjectsFromArray:rest]);
  });
}

// Calls back with your own playlists, and again with YouTube's below them.
static void Library(void (^done)(NSArray<Track *> *)) {
  Mine(@"browse", @{@"browseId" : @"FEmusic_liked_playlists"}, ^(id json) {
    NSArray *own = Collections(json);
    done(own);
    Shelves(@{@"browseId" : @"FEtopics_music"}, 6, @[], @[], ^(NSArray<Track *> *found) {
      if (found.count) done([own arrayByAddingObjectsFromArray:found]);
    });
  });
}

// Calls back once per page, until there are no more or the caller says stop.
static void Playlist(NSDictionary *body, BOOL (^page)(NSArray<Track *> *)) {
  Mine(@"browse", body, ^(id json) {
    NSArray *tracks = Tracks(json);
    NSString *more = Next(json);
    if (page(tracks) && tracks.count && more) Playlist(@{@"continuation" : more}, page);
  });
}

// The answer has the mix and suggestions. Only the songs that belong to the mix name it.
static void Mix(NSString *mix, NSString *video, BOOL (^page)(NSArray<Track *> *)) {
  Mine(@"next", @{@"playlistId" : mix, @"videoId" : video}, ^(id json) {
    NSMutableArray *tiles = [NSMutableArray new], *songs = [NSMutableArray new];
    Find(json, @"tileRenderer", tiles);
    for (NSDictionary *tile in tiles)
      if ([[tile valueForKeyPath:@"onSelectCommand.watchEndpoint.playlistId"] isEqual:mix]) [songs addObject:@{@"tileRenderer" : tile}];
    page(Tracks(songs));
  });
}

// The middle of a picture. Mixes and videos come with wide ones.
static NSImage *Square(NSImage *image) {
  CGFloat side = MIN(image.size.width, image.size.height);
  if (!side) return nil;
  return [NSImage imageWithSize:NSMakeSize(side, side) flipped:NO drawingHandler:^BOOL(NSRect r) {
    [image drawInRect:r fromRect:NSMakeRect((image.size.width - side) / 2, (image.size.height - side) / 2, side, side) operation:NSCompositingOperationCopy fraction:1];
    return YES;
  }];
}

static void Artwork(NSString *address, int size, void (^done)(NSImage *)) {
  static NSCache *kept;
  if (!kept) (kept = [NSCache new]).countLimit = 300;
  address = [address stringByReplacingOccurrencesOfString:@"=w[0-9]+-h[0-9]+" withString:[NSString stringWithFormat:@"=w%d-h%d", size, size]
                                                  options:NSRegularExpressionSearch range:NSMakeRange(0, address.length)];
  NSURL *url = address.length ? [NSURL URLWithString:address] : nil;
  if (!url || [kept objectForKey:address]) return done([kept objectForKey:address ?: @""]);
  [[Net() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
    NSImage *image = data ? Square([[NSImage alloc] initWithData:data]) : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (image) [kept setObject:image forKey:address];
      done(image);
    });
  }] resume];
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
    [[Net() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
      // The list also has video. Take the better sound on its own, or the other one, or everything.
      NSURL *best = url;
#ifdef BUSIC_BLOOD
      uint64_t span = busic_audio(data.bytes, data.length);
      if (span) {
        NSUInteger start = span >> 32, end = (uint32_t)span;
        NSString *address = [[NSString alloc] initWithBytes:(const uint8_t *)data.bytes + start length:end - start encoding:NSUTF8StringEncoding];
        if (address) best = [NSURL URLWithString:address] ?: url;
      }
#else
      NSString *list = [[NSString alloc] initWithData:data ?: NSData.data encoding:NSUTF8StringEncoding] ?: @"";
      for (NSString *kind in @[ @"234", @"233" ]) {
        NSRange found = [list rangeOfString:[NSString stringWithFormat:@"https://[^\"\r\n]+/itag/%@/[^\"\r\n]+", kind] options:NSRegularExpressionSearch];
        if (found.location == NSNotFound) continue;
        best = [NSURL URLWithString:[list substringWithRange:found]] ?: url;
        break;
      }
#endif
      dispatch_async(dispatch_get_main_queue(), ^{ done(best); });
    }] resume];
  });
}

#pragma mark - App

static NSTextField *Label(CGFloat size, NSColor *color) {
  NSTextField *label = [NSTextField labelWithString:@""];
  label.font = [NSFont systemFontOfSize:size];
  label.textColor = color;
  label.lineBreakMode = NSLineBreakByTruncatingTail;
  [label setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  return label;
}

@interface Row : NSStackView
@property NSTextField *title, *artist;
@property NSImageView *art;
@property Track *track;
@end

@implementation Row
- (instancetype)init {
  self = [super initWithFrame:NSZeroRect];
  self.identifier = @"row";
  self.spacing = 10;
  _title = Label(13, NSColor.whiteColor);
  _artist = Label(11, NSColor.secondaryLabelColor);
  _art = [NSImageView new];
  _art.wantsLayer = YES;
  _art.layer.cornerRadius = 4;
  _art.layer.masksToBounds = YES;
  _art.imageScaling = NSImageScaleProportionallyUpOrDown;
  _art.layer.backgroundColor = [NSColor colorWithWhite:0.12 alpha:1].CGColor;
  [_art.widthAnchor constraintEqualToConstant:40].active = YES;
  [_art.heightAnchor constraintEqualToConstant:40].active = YES;
  NSStackView *names = [NSStackView stackViewWithViews:@[ _title, _artist ]];
  names.orientation = NSUserInterfaceLayoutOrientationVertical;
  names.alignment = NSLayoutAttributeLeading;
  names.spacing = 1;
  [self addView:_art inGravity:NSStackViewGravityLeading];
  [self addView:names inGravity:NSStackViewGravityLeading];
  return self;
}
@end

@interface CachedLink : NSObject {
@public
  NSURL *url;
  NSTimeInterval fetched;
}
@end
@implementation CachedLink
@end

@interface LinkRequest : NSObject {
@public
  BOOL prefetch;
}
@end
@implementation LinkRequest
@end

@interface Busic : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@end

@implementation Busic {
  NSStatusItem *_item;
  NSPopover *_popover;
  NSSearchField *_search;
  NSUInteger _searchGeneration, _shownSearchGeneration;
  NSUInteger _libraryGeneration;
  NSTableView *_table;
  NSTextField *_title, *_artist;
  NSImageView *_art;
  NSButton *_play;
  NSSlider *_progress;
  AVPlayer *_player;
  NSButton *_back;
  NSString *_code;  // what the browser is being asked to allow
  Mode _mode;
  NSArray<Track *> *_queue, *_shown, *_lists;  // _shown is what the list has in any mode but Queue
  NSMutableArray<NSNumber *> *_order;  // original position of each shuffled row, including repeats
  NSArray<Track *> *_fresh;     // a newer library, shown the next time it opens
  BOOL _shuffle;
  NSInteger _loop;    // 0 off, 1 the queue, 2 the song
  NSDate *_changed;   // when other rows came under the mouse
  NSButton *_shuffler, *_looper;
  NSSlider *_volume;
  id _open, _playing;  // the loading of the playlist in _shown, and of the one in _queue
  NSInteger _index;
  BOOL _queueSaved;
  NSInteger _savedIndex;
  NSMutableDictionary<NSString *, CachedLink *> *_links;
  NSTimeInterval _lastLinkCleanup;
  NSMutableDictionary<NSString *, LinkRequest *> *_linkRequests;
  NSURL *_activeLink;
  BOOL _retried;
  NSUInteger _failedTracks, _failureLimit;
  BOOL _starting, _pausedByUser;
  NSUInteger _startRequest;
  NSUInteger _queueGeneration;
  BOOL _waitingForMore;
  _Atomic(NSUInteger) _transportGeneration;
  _Atomic(NSUInteger) _playbackModeGeneration;  // Mode changes cancel queued ends but keep failure recovery.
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

  _back = [self button:@"music.note.list" size:14 action:@selector(library) label:@"Playlists"];
  NSStackView *top = [NSStackView stackViewWithViews:@[ _back, _search ]];
  top.spacing = 6;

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

  _shuffler = [self button:@"shuffle" size:12 action:@selector(shuffle) label:@"Shuffle"];
  _looper = [self button:@"repeat" size:12 action:@selector(loop) label:@"Loop"];
  _volume = [NSSlider sliderWithValue:1 minValue:0 maxValue:1 target:self action:@selector(loud)];
  _volume.controlSize = NSControlSizeMini;
  _volume.trackFillColor = NSColor.whiteColor;
  _volume.refusesFirstResponder = YES;
  _volume.accessibilityLabel = @"Volume";
  [_volume.widthAnchor constraintEqualToConstant:96].active = YES;
  NSImageView *speaker = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"speaker.wave.2.fill" accessibilityDescription:nil]];
  speaker.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:10 weight:NSFontWeightRegular];
  speaker.contentTintColor = NSColor.secondaryLabelColor;
  NSStackView *extra = [NSStackView stackViewWithViews:@[ _shuffler, _looper, [NSView new], speaker, _volume ]];
  extra.spacing = 12;
  [extra setCustomSpacing:6 afterView:speaker];

  NSStackView *all = [NSStackView stackViewWithViews:@[ top, scroll, _progress, now, extra ]];
  all.orientation = NSUserInterfaceLayoutOrientationVertical;
  all.spacing = 10;
  all.edgeInsets = NSEdgeInsetsMake(12, 12, 12, 12);
  for (NSView *v in all.arrangedSubviews) [v.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-24].active = YES;
  [all.widthAnchor constraintEqualToConstant:300].active = YES;
  [all.heightAnchor constraintEqualToConstant:474].active = YES;
  all.wantsLayer = YES;
  all.layer.backgroundColor = NSColor.blackColor.CGColor;
  return all;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
  if ([NSRunningApplication runningApplicationsWithBundleIdentifier:NSBundle.mainBundle.bundleIdentifier].count > 1) return [NSApp terminate:nil];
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
  _linkRequests = [NSMutableDictionary new];
  _queue = [NSUserDefaults.standardUserDefaults arrayForKey:@"queue"] ?: @[];
  _index = MAX(0, MIN([NSUserDefaults.standardUserDefaults integerForKey:@"index"], (NSInteger)_queue.count - 1));
  _player = [AVPlayer new];
  _player.audiovisualBackgroundPlaybackPolicy = AVPlayerAudiovisualBackgroundPlaybackPolicyContinuesIfPossible;

  NSViewController *controller = [NSViewController new];
  controller.view = [self layout];
  NSUserDefaults *kept = NSUserDefaults.standardUserDefaults;
  _shuffle = [kept boolForKey:@"shuffle"];
  if (_shuffle) {
    NSDictionary *saved = [kept dictionaryForKey:@"shuffleOrder"];
    NSArray *order = saved[@"positions"];
    NSUInteger count = _queue.count;
    BOOL valid = [saved[@"queue"] isEqual:_queue] && [order isKindOfClass:NSArray.class] && order.count == count;
    if (valid) {
      // Distinct positions in range form a permutation, even with repeated tracks.
      NSMutableData *flags = [NSMutableData dataWithLength:count];
      uint8_t *seen = flags.mutableBytes;
      Class number = NSNumber.class;
      for (NSNumber *position in order) {
        double value = [position isKindOfClass:number] ? position.doubleValue : -1;
        if (!(value >= 0 && value < count) || value != (NSUInteger)value || seen[(NSUInteger)value]) {
          valid = NO;
          break;
        }
        seen[(NSUInteger)value] = 1;
      }
    }
    if (valid) _order = [order mutableCopy];
    else [self resetOrder];  // Older saves have no positions.
  }
  [self sanitizeQueue];
  _loop = MIN(MAX([kept integerForKey:@"loop"], 0), 2);
  if ([kept objectForKey:@"volume"]) _volume.doubleValue = [kept doubleForKey:@"volume"];
  [self controls];
  [self loud];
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
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(ended:) name:AVPlayerItemDidPlayToEndTimeNotification object:nil];

  MPRemoteCommandCenter *keys = MPRemoteCommandCenter.sharedCommandCenter;
  MPRemoteCommandHandlerStatus (^ok)(void (^)(void)) = ^(void (^act)(void)) { act(); return MPRemoteCommandHandlerStatusSuccess; };
  [keys.togglePlayPauseCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { return ok(^{ [me toggle]; }); }];
  [keys.playCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { return ok(^{ [me play]; }); }];
  [keys.pauseCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { return ok(^{ [me pause]; }); }];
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
    if (Login()) [menu addItemWithTitle:@"Sign out" action:@selector(signOut) keyEquivalent:@""].target = self;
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
  const NSTimeInterval lifetime = 4 * 3600;
  CachedLink *cached = _links[video];
  NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
  BOOL future = cached && cached->fetched > now;
  if (cached && !future && now - cached->fetched < lifetime) {
    if (done) done(cached->url);
    return;
  }

  if (!done && _linkRequests[video]) return;

  // Sweep on hourly misses or when a clock rollback leaves future timestamps.
  if (future || now - _lastLinkCleanup >= 3600 || now < _lastLinkCleanup) {
    _lastLinkCleanup = now;
    for (NSString *key in _links.allKeys) {
      NSTimeInterval age = now - _links[key]->fetched;
      if (age < 0 || age >= lifetime) [_links removeObjectForKey:key];
    }
  } else if (cached) [_links removeObjectForKey:video];
  LinkRequest *request = [LinkRequest new];
  request->prefetch = !done;
  _linkRequests[video] = request;
  Stream(video, ^(NSURL *url) {
    if (self->_linkRequests[video] == request) {
      [self->_linkRequests removeObjectForKey:video];
      if (url) {
        CachedLink *entry = [CachedLink new];
        entry->url = url;
        entry->fetched = NSDate.timeIntervalSinceReferenceDate;
        self->_links[video] = entry;
      } else [self->_links removeObjectForKey:video];
    }
    if (done) done(url);
  });
}

- (void)saveQueue {
  [NSUserDefaults.standardUserDefaults setObject:_queue forKey:@"queue"];
  [NSUserDefaults.standardUserDefaults setInteger:_index forKey:@"index"];
  if (_order) [NSUserDefaults.standardUserDefaults setObject:@{@"queue" : _queue, @"positions" : _order} forKey:@"shuffleOrder"];
  else [NSUserDefaults.standardUserDefaults removeObjectForKey:@"shuffleOrder"];
  _queueSaved = YES;
  _savedIndex = _index;
}

- (void)start {
  _failedTracks = 0;
  [self startAsRetry:NO];
}

- (void)startAsRetry:(BOOL)retry {
  _waitingForMore = NO;
  _retried = retry;
  NSUInteger request = ++_startRequest;
  NSUInteger transport = _transportGeneration;
  Track *track = self.current;
  _starting = track != nil;
  _pausedByUser = NO;
  if (!track) return;
  [_player replaceCurrentItemWithPlayerItem:nil];
  [self show];
  // The first start also saves any repairs made when restoring the queue.
  if (!_queueSaved) [self saveQueue];
  else if (_savedIndex != _index) {
    [NSUserDefaults.standardUserDefaults setInteger:_index forKey:@"index"];
    _savedIndex = _index;
  }
  NSString *video = track[@"id"];
  void (^play)(NSURL *) = ^(NSURL *url) {
    if (self->_startRequest != request || self.current != track) return;
    self->_starting = NO;
    if (!url) {
      self->_artist.stringValue = @"Can't play this one";
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self->_startRequest == request && self->_transportGeneration == transport) [self advanceAfterFailure:YES];
      });
      return;
    }
    self->_activeLink = url;
    [self->_player replaceCurrentItemWithPlayerItem:[AVPlayerItem playerItemWithURL:url]];
    [self->_player play];
    if (self->_index + 1 < (NSInteger)self->_queue.count) [self link:self->_queue[self->_index + 1][@"id"] then:nil];
  };
  LinkRequest *pending = _linkRequests[video];
  if (!retry && pending && pending->prefetch) {
    // Give a queued prefetch reply one turn before looking up the link.
    pending->prefetch = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self->_startRequest == request) [self link:video then:play];
    });
  } else [self link:video then:play];
}

- (void)play {
  AVPlayerItem *item = _player.currentItem;
  if (_starting || (!_pausedByUser && item && _player.timeControlStatus != AVPlayerTimeControlStatusPaused)) return;
  _transportGeneration++;
  _failedTracks = 0;
  if (!item) return [self start];
  if (item.status == AVPlayerItemStatusFailed) {
    NSString *video = self.current[@"id"];
    CachedLink *cached = _links[video];
    if (cached && cached->url == _activeLink) [_links removeObjectForKey:video];
    return [self startAsRetry:YES];
  }
  // Play can arrive before the end notification runs on the main queue.
  CMTime length = item.duration, position = item.currentTime;
  if (_waitingForMore || (CMTIME_IS_NUMERIC(length) && length.value > 0 && CMTIME_IS_NUMERIC(position) && CMTimeCompare(position, length) >= 0))
    [_player seekToTime:kCMTimeZero];
  _waitingForMore = NO;
  _pausedByUser = NO;
  [_player play];
}

- (void)pause {
  if (_pausedByUser) return;
  _transportGeneration++;
  _pausedByUser = YES;
  _startRequest++;
  _starting = NO;
  [_player pause];
}

- (void)toggle {
  if (_starting || (_player.currentItem && _player.timeControlStatus != AVPlayerTimeControlStatusPaused)) [self pause];
  else [self play];
}

- (void)next {
  [self advanceAfterFailure:NO];
}

- (void)advanceAfterFailure:(BOOL)failed {
  BOOL last = _index + 1 >= (NSInteger)_queue.count;
  if (failed) {
    if (!_failedTracks) _failureLimit = 0;
    _failedTracks++;
    if (last && !_loop && !_failureLimit) {
      _waitingForMore = YES;
      return;
    }
    if (_failedTracks >= (_failureLimit ?: _queue.count)) return;
  }
  if (!failed && last && !_loop && (!_waitingForMore || _failedTracks)) {
    AVPlayerItem *item = _player.currentItem;
    if (!item || item.status == AVPlayerItemStatusFailed) return;
  }
  _transportGeneration++;
  if (last && !_loop) {
    // Keep the finished item rewindable, but stop waiting for an automatic advance.
    if (_waitingForMore) _pausedByUser = YES;
    return;
  }
  _index = last ? 0 : _index + 1;
  // A late first page continues the same failed pass.
  if (failed || (!_loop && _waitingForMore && _failedTracks && !_pausedByUser)) [self startAsRetry:NO];
  else [self start];
  if (_index + 3 > (NSInteger)_queue.count && !_loop) [self radio];
}

- (void)previous {
  AVPlayerItem *item = _player.currentItem;
  BOOL rewind = _index == 0 || CMTimeGetSeconds(_player.currentTime) > 4;
  if (rewind && (!item || item.status == AVPlayerItemStatusFailed)) return;
  _transportGeneration++;
  _waitingForMore = NO;
  if (rewind) return [_player seekToTime:kCMTimeZero];
  _index--;
  [self start];
}

- (void)seek {
  AVPlayerItem *item = _player.currentItem;
  if (!item) return;
  CMTime length = item.duration;
  if (item.status == AVPlayerItemStatusFailed || !CMTIME_IS_NUMERIC(length) || length.value <= 0) {
    if (_waitingForMore) _pausedByUser = YES;
    return;
  }
  _transportGeneration++;
  _waitingForMore = NO;
  [_player seekToTime:CMTimeMultiplyByFloat64(length, _progress.doubleValue)];
}

// Fills up what comes after the last song with songs like it.
// Puts more songs into the queue. While shuffled, each goes anywhere among those still to come.
- (void)extend:(NSArray<Track *> *)more {
  if (!more.count && _queueSaved) return;
  NSMutableArray *queue = [_queue mutableCopy];
  BOOL movedRows = NO;
  for (Track *track in more) {
    NSUInteger next = MIN((NSUInteger)_index + 1, queue.count);
    NSUInteger at = _shuffle ? next + arc4random_uniform((uint32_t)(queue.count - next + 1)) : queue.count;
    if (at < _queue.count) movedRows = YES;
    [_order insertObject:@(queue.count) atIndex:at];
    [queue insertObject:track atIndex:at];
  }
  _queue = queue;
  // Try the first new batch, but do not let every radio reply extend a failed pass.
  if (_failedTracks && !_failureLimit && more.count) {
    _failureLimit = queue.count;
    if (_loop) _waitingForMore = NO;
  }
  [self saveQueue];
  if (_mode == Queue && movedRows) _changed = NSDate.date;
}

- (void)sanitizeQueue {
  NSMutableArray *queue = nil;
  NSMutableIndexSet *invalid = nil, *removed = nil;
  for (NSInteger i = (NSInteger)_queue.count - 1; i >= 0; i--) {
    Track *row = _queue[i];
    NSString *video = [row isKindOfClass:NSDictionary.class] ? row[@"id"] : nil;
    if (![video isKindOfClass:NSString.class] || ![video stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
      if (!invalid) {
        invalid = [NSMutableIndexSet indexSet];
        if (_shuffle) removed = [NSMutableIndexSet indexSet];
      }
      [invalid addIndex:i];
      if (_shuffle) [removed addIndex:_order[i].unsignedIntegerValue];
      if (i < _index) _index--;
      continue;
    }
    BOOL title = [row[@"title"] isKindOfClass:NSString.class];
    BOOL artist = [row[@"artist"] isKindOfClass:NSString.class];
    BOOL art = [row[@"art"] isKindOfClass:NSString.class];
    if (title && artist && art) continue;
    NSMutableDictionary *track = [row mutableCopy];
    if (!title) track[@"title"] = @"";
    if (!artist) track[@"artist"] = @"";
    if (!art) track[@"art"] = @"";
    if (!queue) queue = [_queue mutableCopy];
    queue[i] = track;
  }
  if (invalid) {
    if (!queue) queue = [_queue mutableCopy];
    [queue removeObjectsAtIndexes:invalid];
    [_order removeObjectsAtIndexes:invalid];
  }
  // Close gaps in the original positions without matching duplicate tracks by id.
  if (removed.count) {
    for (NSUInteger i = 0; i < _order.count; i++) {
      NSUInteger position = _order[i].unsignedIntegerValue;
      _order[i] = @(position - [removed countOfIndexesInRange:NSMakeRange(0, position)]);
    }
  }
  if (queue) _queue = queue;
  _index = MIN(_index, MAX(0, (NSInteger)_queue.count - 1));
}

- (void)resetOrder {
  _order = [NSMutableArray arrayWithCapacity:_queue.count];
  for (NSUInteger i = 0; i < _queue.count; i++) [_order addObject:@(i)];
}

// Leaves the song that plays and mixes all others behind it.
- (void)mix {
  [self resetOrder];
  if (!_queue.count) return;
  [_order removeObjectAtIndex:_index];
  for (NSUInteger i = _order.count; i > 1; i--) [_order exchangeObjectAtIndex:i - 1 withObjectAtIndex:arc4random_uniform((uint32_t)i)];
  [_order insertObject:@(_index) atIndex:0];
  NSMutableArray *queue = [NSMutableArray arrayWithCapacity:_queue.count];
  for (NSNumber *position in _order) [queue addObject:_queue[position.unsignedIntegerValue]];
  _queue = queue;
  _index = 0;
}

- (void)shuffle {
  _playbackModeGeneration++;
  if (_waitingForMore && !_failedTracks) _pausedByUser = YES;
  _shuffle = !_shuffle;
  if (_shuffle) [self mix];
  else {
    NSMutableArray *queue = [_queue mutableCopy];
    for (NSUInteger i = 0; i < _queue.count; i++) queue[_order[i].unsignedIntegerValue] = _queue[i];
    _queue = queue;
    _index = _queue.count ? _order[_index].integerValue : 0;
    _order = nil;
  }
  [self saveQueue];
  [self controls];
  if (_mode == Queue) [self go:Queue with:nil];
}

- (void)loop {
  _playbackModeGeneration++;
  if (_waitingForMore && !_failedTracks) _pausedByUser = YES;
  _loop = (_loop + 1) % 3;
  [self controls];
}

- (void)loud {
  _player.volume = _volume.doubleValue * _volume.doubleValue;  // the ear hears steps, not amounts
  [NSUserDefaults.standardUserDefaults setDouble:_volume.doubleValue forKey:@"volume"];
}

- (void)controls {
  [NSUserDefaults.standardUserDefaults setBool:_shuffle forKey:@"shuffle"];
  [NSUserDefaults.standardUserDefaults setInteger:_loop forKey:@"loop"];
  _shuffler.contentTintColor = _shuffle ? Red() : NSColor.secondaryLabelColor;
  _looper.contentTintColor = _loop ? Red() : NSColor.secondaryLabelColor;
  _looper.image = [[NSImage imageWithSystemSymbolName:_loop == 2 ? @"repeat.1" : @"repeat" accessibilityDescription:@[ @"Loop", @"Looping all", @"Looping this song" ][_loop]]
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightSemibold]];
}

// At the end of a song.
- (void)ended:(NSNotification *)note {
  id item = note.object;
  NSUInteger transport = _transportGeneration;
  NSUInteger mode = _playbackModeGeneration;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!item || item != self->_player.currentItem) return;
    if (self->_pausedByUser || transport != self->_transportGeneration) return;
    if (mode != self->_playbackModeGeneration) return;
    self->_failedTracks = 0;
    if (!self->_loop && self->_index + 1 == (NSInteger)self->_queue.count) {
      self->_waitingForMore = YES;
      return;
    }
    if (self->_loop != 2) return [self next];
    [self->_player seekToTime:kCMTimeZero];
    [self->_player play];
  });
}

- (void)radio {
  NSUInteger generation = _queueGeneration;
  Track *seed = _queue.lastObject;
  Ask(@"next", @{@"videoId" : seed[@"id"], @"playlistId" : [@"RDAMVM" stringByAppendingString:seed[@"id"]], @"isAudioOnly" : @YES}, ^(NSArray<Track *> *more) {
    if (self->_queueGeneration != generation || self->_queue.lastObject != seed) return;
    NSMutableSet *have = [NSMutableSet setWithArray:[self->_queue valueForKey:@"id"]];
    NSMutableArray *fresh = [NSMutableArray new];
    for (Track *track in more) {
      if ([have containsObject:track[@"id"]]) continue;
      [have addObject:track[@"id"]];
      [fresh addObject:track];
    }
    [self extend:fresh];
    [self->_table reloadData];
    if (self->_waitingForMore && !self->_pausedByUser && fresh.count) return [self next];
    if (self->_index + 1 < (NSInteger)self->_queue.count) [self link:self->_queue[self->_index + 1][@"id"] then:nil];
  });
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
  AVPlayerItem *item = _player.currentItem;
  NSUInteger transport = _transportGeneration;
  BOOL failed = item.status == AVPlayerItemStatusFailed;
  dispatch_async(dispatch_get_main_queue(), ^{
    BOOL paused = self->_player.timeControlStatus == AVPlayerTimeControlStatusPaused;
    self->_play.image = [[NSImage imageWithSystemSymbolName:paused ? @"play.fill" : @"pause.fill" accessibilityDescription:paused ? @"Play" : @"Pause"]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:18 weight:NSFontWeightRegular]];
    [self announce];
    // A link that went bad gets one new try, then the next song.
    if (failed && item == self->_player.currentItem) {
      NSString *video = self.current[@"id"];
      [self->_player replaceCurrentItemWithPlayerItem:nil];
      CachedLink *cached = self->_links[video];
      if (cached && cached->url == self->_activeLink) [self->_links removeObjectForKey:video];
      if (self->_pausedByUser || transport != self->_transportGeneration) return;
      if (self->_retried) return [self advanceAfterFailure:YES];
      [self startAsRetry:YES];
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
  if (track && _mode == Queue) [_table scrollRowToVisible:_index];
  if (!track) return;
  Artwork(track[@"art"], 240, ^(NSImage *image) {
    if (self.current != track) return;
    self->_art.image = image;
    [self announce];
  });
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return self.rows.count; }

- (CGFloat)tableView:(NSTableView *)table heightOfRow:(NSInteger)row { return [self.rows[row][@"id"] length] ? 48 : 40; }

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
  Track *track = self.rows[row];
  if (![track[@"id"] length]) {
    NSTextField *heading = Label(15, NSColor.whiteColor);
    heading.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    heading.stringValue = track[@"title"];
    NSStackView *cell = [NSStackView stackViewWithViews:@[ heading ]];
    cell.alignment = NSLayoutAttributeBottom;
    cell.edgeInsets = NSEdgeInsetsMake(0, 0, 6, 0);
    return cell;
  }
  Row *cell = [table makeViewWithIdentifier:@"row" owner:nil] ?: [Row new];
  cell.title.stringValue = track[@"title"];
  cell.artist.stringValue = track[@"artist"];
  cell.artist.hidden = !cell.artist.stringValue.length;
  cell.title.textColor = _mode != Lists && [track[@"id"] isEqual:self.current[@"id"]] && (_mode != Queue || row == _index) ? Red() : NSColor.whiteColor;
  if (cell.track == track) return cell;
  cell.track = track;
  cell.art.image = nil;
  Artwork(track[@"art"], 120, ^(NSImage *image) {
    if (cell.track == track) cell.art.image = image;
  });
  return cell;
}

#pragma mark - Searching

- (void)controlTextDidChange:(NSNotification *)note {
  _searchGeneration++;
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(find) object:nil];
  if (_search.stringValue.length) return [self performSelector:@selector(find) withObject:nil afterDelay:0.25];
  [self go:Queue with:nil];
}

- (void)find {
  NSString *query = _search.stringValue;
  if (!query.length) return;
  NSUInteger generation = _searchGeneration;
  // params asks for songs only
  Ask(@"search", @{@"query" : query, @"params" : @"EgWKAQIIAWoKEAkQBRAKEAMQBA=="}, ^(NSArray<Track *> *found) {
    if (self->_searchGeneration != generation || ![self->_search.stringValue isEqual:query]) return;
    self->_shownSearchGeneration = generation;
    [self go:Search with:found];
  });
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
  if (command == @selector(insertNewline:) && _mode == Search && _shownSearchGeneration == _searchGeneration && _shown.count) [self choose:0];
  else if (command == @selector(cancelOperation:) && !_search.stringValue.length) [_popover close];
  else return NO;
  return YES;
}

- (void)pick {
  if (_mode == Search && _shownSearchGeneration != _searchGeneration) return;
  // The second click of a double one, or one meant for the rows that were just here, must not pick a song.
  if (NSApp.currentEvent.clickCount > 1 || -_changed.timeIntervalSinceNow < 0.35) return;
  if (_table.clickedRow >= 0) [self choose:_table.clickedRow];
}

- (void)choose:(NSInteger)row {
  Track *track = self.rows[row];
  if (_mode == Lists) return [track[@"id"] length] ? [self openList:track[@"id"]] : (void)0;
  if (_mode == Queue) {
    _index = row;
    return [self start];
  }
  // A search result starts a radio from that song, a playlist goes on with its next one.
  BOOL found = _mode == Search;
  _queueGeneration++;
  _queue = found ? @[ track ] : _shown;
  _queueSaved = NO;
  _index = found ? 0 : row;
  _playing = found ? nil : _open;
  if (_shuffle) [self mix];
  _search.stringValue = @"";
  [self go:Queue with:nil];
  [self start];
  if (found) [self radio];
}

- (NSArray<Track *> *)rows { return _mode == Queue ? _queue : _shown; }

- (void)go:(Mode)mode with:(NSArray<Track *> *)rows {
  _mode = mode;
  _shown = rows;
  _changed = NSDate.date;
  if (mode != List) _open = nil;
  BOOL deep = mode == Lists || mode == List;
  _back.image = [[NSImage imageWithSystemSymbolName:deep ? @"chevron.left" : @"music.note.list" accessibilityDescription:deep ? @"Back" : @"Playlists"]
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightRegular]];
  [_table reloadData];
  NSInteger top = mode == Queue ? _index : 0;
  if (top < (NSInteger)self.rows.count) [_table scrollRowToVisible:top];
}

#pragma mark - Account

- (void)library {
  if (_mode == List) return [self go:Lists with:_lists];
  if (_mode == Lists) return [self go:Queue with:nil];
  if (!Login()) return [self signIn];
  _search.stringValue = @"";
  if (_fresh) _lists = _fresh;
  _fresh = nil;
  BOOL first = _lists == nil;
  NSUInteger generation = ++_libraryGeneration;
  [self go:Lists with:_lists ?: @[]];
  Library(^(NSArray<Track *> *lists) {
    if (self->_libraryGeneration != generation || !lists.count) return;
    // Rows that you see never change places. YouTube's come in below yours, a newer library waits for the next time.
    if (!first) return (void)(self->_fresh = lists.count >= self->_lists.count / 2 ? lists : nil);
    self->_lists = lists;
    if (self->_mode != Lists) return;
    self->_shown = lists;
    [self->_table reloadData];
  });
}

- (void)openList:(NSString *)list {
  if ([list hasPrefix:@"https:"]) return (void)[NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:list]];
  [self go:List with:@[]];
  id load = _open = [NSObject new];
  __block NSUInteger songs = 0;
  BOOL (^add)(NSArray<Track *> *) = ^BOOL(NSArray<Track *> *page) {
    songs += page.count;
    if (self->_open == load) self->_shown = [self->_shown arrayByAddingObjectsFromArray:page];
    if (self->_playing == load) {
      [self extend:page];
      if (self->_waitingForMore && !self->_pausedByUser && page.count) [self next];
    }
    [self->_table reloadData];
    if ([list hasPrefix:@"VLRD"] && songs >= 150) return NO;  // YouTube's mixes never end
    return self->_open == load || self->_playing == load;
  };
  NSArray *mix = [list componentsSeparatedByString:@" "];
  mix.count == 2 ? Mix(mix[0], mix[1], add) : Playlist(@{@"browseId" : list}, add);
}

- (void)signIn {
  NSDictionary *body = @{@"client_id" : TV()[@"client_id"], @"scope" : @"http://gdata.youtube.com https://www.googleapis.com/auth/youtube",
                         @"device_id" : NSUUID.UUID.UUIDString, @"device_model" : @"ytlr::"};
  Send(@"https://www.youtube.com/o/oauth2/device/code", body, @{}, ^(id json) {
    self->_code = [json valueForKey:@"device_code"];
    if (!self->_code) return;
    NSString *code = [json valueForKey:@"user_code"], *page = [NSString stringWithFormat:@"%@?user_code=%@", [json valueForKey:@"verification_url"], code];
    [self go:Lists with:@[ @{@"id" : page, @"title" : code, @"artist" : @"Allow this code in your browser", @"art" : @""} ]];
    [self openList:page];
    [self wait:self->_code every:[[json valueForKey:@"interval"] doubleValue]];
  });
}

- (void)wait:(NSString *)code every:(double)seconds {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, MAX(seconds, 5) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (![self->_code isEqual:code]) return;
    Token(@"http://oauth.net/grant_type/device/1.0", @"code", code, ^(NSString *error) {
      if ([@[ @"authorization_pending", @"slow_down", @"offline" ] containsObject:error ?: @""])
        return [self wait:code every:[error isEqual:@"slow_down"] ? seconds + 5 : seconds];
      self->_code = nil;
      [self go:Queue with:nil];
      if (error) return;
      [self library];
      if (!self->_popover.shown) [self click:self->_item.button];
    });
  });
}

- (void)signOut {
  Send([@"https://oauth2.googleapis.com/revoke?token=" stringByAppendingString:Login()], @{}, @{}, ^(id json) {});
  [NSUserDefaults.standardUserDefaults removeObjectForKey:@"login"];
  pass = nil;
  _libraryGeneration++;
  _lists = nil;
  _fresh = nil;
  _playing = nil;
  if (_mode == Lists || _mode == List) [self go:Queue with:nil];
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

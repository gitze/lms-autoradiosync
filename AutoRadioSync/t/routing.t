#!/usr/bin/perl
# Seam 3b: which streams the plugin relays. Everything it does not relay must
# get exactly what core would have given it.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use FakeLyrion;

my $root = "$FindBin::Bin/..";
unshift @INC, sub { my $f = $_[1]; return unless $f =~ m{^Plugins/AutoRadioSync/(.+)}; open my $fh, '<', "$root/$1" or return; $fh };
require Plugins::AutoRadioSync::Plugin;

# core loads handler classes by file name (Slim::bootstrap::tryModuleLoad)
for my $class (qw(Plugins::AutoRadioSync::HTTP Plugins::AutoRadioSync::HTTPS)) {
	(my $file = "$class.pm") =~ s{::}{/}g;
	delete $INC{$file};
	ok eval { require $file; 1 }, "$class loads from its own file" or diag $@;
}

Plugins::AutoRadioSync::Plugin->initPlugin;
is_deeply [sort Slim::Player::ProtocolHandlers->registeredHandlers], [qw(http https)], 'the plugin takes over http and https, no scheme of its own';

my $RELAY = 'Plugins::AutoRadioSync::ProtocolHandler';
my $n = 0;

# what the player ends up with for this song, asked the way Song::open asks
sub play { my $s = stream(@_); ref $s && $s->isa($RELAY) ? 'relay' : $s }

sub stream {
	my ($handler, $client, %song) = @_;
	my $song = FakeLyrion::Song->new(url => 'http://radio.test/live' . ++$n, %song);
	FakeLyrion::busy($song, $client);    # alone on it, a player plays it as core does (t/solo.t)
	return 'direct' if $handler->canDirectStreamSong($client, $song);
	return $handler->new({ url => $song->streamUrl, client => $client, song => $song, transcoder => { command => '-' } });
}

my $H  = 'Plugins::AutoRadioSync::HTTP';
my $c  = sub { FakeLyrion::Client->new('c' . ++$n, @_) };

is play($H, $c->()), 'relay', 'live mp3 radio on a squeezelite is relayed';
is play('Plugins::AutoRadioSync::HTTPS', $c->(), url => 'https://radio.test/live'), 'relay', 'https too';

# a scan resolved the URL to another scheme; Song asks the handler again
subtest 'the handler for a song whose URL changed scheme, as core decides it' => sub {
	my $resolved = sub { FakeLyrion::Song->new(url => "$_[0]://radio.test/moved" . ++$n) };
	is $H->currentTrackHandler(undef, $resolved->('https')), 'Plugins::AutoRadioSync::HTTPS', 'http upgraded to https: our https handler';
	is 'Plugins::AutoRadioSync::HTTPS'->currentTrackHandler(undef, $resolved->('http')), 'Plugins::AutoRadioSync::HTTPS', 'https downgraded to http: keeps itself, like core\'s HTTPS';
	is play('Plugins::AutoRadioSync::HTTPS', $c->(), url => 'http://radio.test/downgraded'), 'relay', '... and relays the http stream';
};

my $synced = $c->(); $synced->{synced} = 1;
is play($H, $synced), 'direct', 'a player in a sync group: as core';

# as seen on a real server: bridges report model squeezelite, only the model name tells
for my $name (qw(CastBridge UPnPBridge)) {
	my $bridge = $c->(); $bridge->{modelName} = $name;
	is play($H, $bridge), 'direct', "a $name player: as core (ignores strm p/a, coarse play points; docs/adr/0001)";
}
my $airplay = $c->(); $airplay->{modelName} = 'RaopBridge';
is play($H, $airplay), 'relay', 'an AirPlay bridge player is relayed (takes strm p/a/u like squeezelite)';
my $pcp = $c->(); $pcp->{modelName} = 'SqueezeLite-pCP';
is play($H, $pcp), 'relay', 'piCorePlayer is relayed';

my $excluded = $c->(); $FakeLyrion::prefs{ $excluded->id }{exclude} = 1;
is play($H, $excluded), 'direct', 'a player excluded on its settings page: as core';

is play($H, $c->(), duration => 3600), 'direct', 'a podcast (has a duration): as core';
is play($H, $c->(), type => 'aac'), 'relay', 'aac (ADTS) is relayed';
is play($H, $c->(), type => 'ogg'), 'direct', 'ogg: as core';
is stream($H, $c->(), type => $_)->contentType, $_, "the relay stream says it is $_" for qw(mp3 aac);

# the station after TuneIn's pre-roll ad: core does not scan a playlist's next stream, so its track has no
# content type yet and core's Song::open takes the format from the URL (#39)
is play($H, $c->(), url => 'http://radio.test/live.mp3', type => undef), 'relay', 'a playlist\'s unscanned next stream (format from its URL, as core) is relayed';

subtest 'a stream the relay does not take says why in the log' => sub {
	local $FakeLyrion::infolog = 1;
	@FakeLyrion::info = ();
	my $synced = $c->(); $synced->{synced} = 1;
	play($H, $synced, type => 'ogg');
	like $FakeLyrion::info[-1], qr/^\Q${\ $synced->name }\E: http:\S+ not relayed: player in a sync group$/, 'player, URL and reason';
};

# core pipes what new() returns into the player's own transcoder (stream mode I), so a transcoding player can share the relay
my $lame = { command => '[lame] --silent -q 9 -B 64 --mp3input - -', streamMode => 'I' };
my $song = FakeLyrion::Song->new(url => 'http://radio.test/live' . ++$n);
my $lamed = $c->();
FakeLyrion::busy($song, $lamed);
isa_ok $H->new({ url => $song->streamUrl, client => $lamed, song => $song, transcoder => $lame }), $RELAY,
	'a player with a bitrate limit (transcoded by lame)';

subtest 'players redirected to different servers of one station share a relay' => sub {
	my @s = map {
		my $song = FakeLyrion::Song->new(url => "http://node-$_.radio.test/live", redir => 'http://radio.test/lb');
		my $client = $c->();
		FakeLyrion::busy($song, $client);
		$H->new({ url => $song->streamUrl, client => $client, song => $song, transcoder => { command => '-' } });
	} 1, 2;
	is $s[0]{station}, $s[1]{station}, 'one station';
	is $s[0]{station}{url}, 'http://radio.test/lb', 'fetched from the URL the user chose';
};

# Planet Radio puts the time of the play into AdsWizz's per-listener parameters (aw_0_*, amsparams) (#58)
subtest 'a station whose URL carries per-listener ad parameters is one station' => sub {
	my $planet = sub {
		my ($file, $t) = @_;
		"https://stream.radio.test/$file?direct=true&aw_0_1st.playerid=BMUK_slimserver&amsparams=playerid:slimserver;skey:$t;&aw_0_1st.skey=" . ($t - 60);
	};
	my $open = sub {
		my $song = FakeLyrion::Song->new(url => $_[0]);
		my $client = $c->();
		FakeLyrion::busy($song, $client);
		$H->new({ url => $song->streamUrl, client => $client, song => $song, transcoder => { command => '-' } });
	};
	my @s = map { $open->($planet->('absolute.mp3', 1797817804 + $_)) } 0, 4;
	is $s[0]{station}, $s[1]{station}, 'players started seconds apart: one station';
	is $s[0]{station}{url}, 'https://stream.radio.test/absolute.mp3?direct=true', 'keyed without the ad parameters';
	is $s[0]{station}{http}{args}{request}->uri, $planet->('absolute.mp3', 1797817804), 'fetched with them, from the first player\'s URL';
	isnt $open->($planet->('absolutehigh.aac', 1797817804))->{station}, $s[0]{station}, 'the AAC stream is another station';
	isnt $open->('https://stream.radio.test/absolute.mp3?direct=false')->{station}, $s[0]{station}, 'other parameters still tell stations apart';
};

# TuneIn's Tune.ashx lists one station in several formats (aacp_96, mp3_128); core plays the next entry on each
# play after a stop, and on the plugin's own restart (+0): StreamingController::_StopGetNext, clonePlaylistSong (#48)
subtest 'a player takes the entry of a playlist that others already get from the relay' => sub {
	my $tune = 'http://opml.radiotime.test/Tune.ashx?id=s' . ++$n;
	my @entries = map { FakeLyrion::Song->new(url => "http://node-1.radio.test/$_", redir => "https://radio.test/$_$n", type => /aac/ ? 'aac' : 'mp3') } qw(aacp_96 mp3_128);
	$FakeLyrion::playlists{$tune} = \@entries;
	FakeLyrion::busy($entries[1], $c->());    # another player plays it as core does
	# core's choice of entry, then getNextSong and Song::open
	my $play = sub {
		my ($client, $i) = @_;
		my $song = FakeLyrion::Song->new(track => $tune, url => $entries[$i]->url, playlist => 1, entry => $entries[$i], client => $client, handler => $H);
		my $next;
		$song->currentTrackHandler->getNextTrack($song, sub { $next = 1 }, sub { });
		ok $next, 'core goes on to open it';
		return ($song, $song->currentTrackHandler->new({ url => $song->streamUrl, client => $client, song => $song, transcoder => { command => '-' } }));
	};

	my ($first, $s1) = $play->($c->(), 1);
	is $first->currentTrack, $entries[1], 'the first player keeps core\'s choice';
	my ($second, $s2) = $play->($c->(), 0);
	is $second->currentTrack, $entries[1], 'the next one plays the entry already relayed';
	is $second->streamUrl, $entries[1]->url, '... from its URL';
	is $s2->{station}, $s1->{station}, '... on the same station';

	Plugins::AutoRadioSync::Plugin::fail($s1->{station}, 'connect timed out');
	my ($third) = $play->($c->(), 0);
	is $third->currentTrack, $entries[0], 'the shared one failed: the other entry plays';

	delete $FakeLyrion::playlists{$tune};
	$play->($c->(), 0);    # core goes on without the plugin's choice
};

# a relayed player and its stream
sub relayed {
	my $client = $c->();
	my $song = FakeLyrion::Song->new(url => 'http://node.radio.test/fail' . ++$n, redir => "http://radio.test/fail$n");
	FakeLyrion::busy($song, $client);
	my $s = $H->new({ url => $song->streamUrl, client => $client, song => $song, transcoder => { command => '-' } });
	return ($client, $s, $song);
}

subtest 'a station the relay cannot fetch plays directly' => sub {
	my ($client, $s, $song) = relayed();
	FakeLyrion::station_http()->{args}{onError}->(FakeLyrion::station_http(), 'connect timed out');
	is_deeply $client->{calls}, [['playlist', 'jump', 0]], 'the player is restarted';
	is play($H, $client, url => $song->streamUrl, redir => $song->redir), 'direct', '... and now gets the station from core';
};

subtest 'a station the relay gave up is closed once' => sub {
	local $FakeLyrion::infolog = 1;
	my (undef, $s) = relayed();
	my $station = $s->{station};
	FakeLyrion::station_http()->{args}{onError}->(FakeLyrion::station_http(), 'connect timed out');
	$s->close;    # core ends the player's stream
	FakeLyrion::fire($station);    # 30 s later
	is scalar(grep { $_ eq "close station $station->{url}" } @FakeLyrion::info), 1, 'closed and logged once';
};

subtest 'a relayed song is live, so core retries it when it drops (core sets this only from headers it reads itself)' => sub {
	my (undef, undef, $song) = relayed();
	ok $song->isLive, 'live';
};

for my $drop (['ends', onBody => ()], ['is reset', onError => 'Connection reset by peer']) {
	subtest "a station that $drop->[0] after playing a while: its streams end, core retries them through the relay" => sub {
		my ($client, $s, $song) = relayed();
		my $http = FakeLyrion::station_http();
		$s->{station}{opened} -= 20;    # the station has run for 20 s
		$http->{args}{ $drop->[1] }->($http, $drop->[2]);
		is_deeply $client->{calls}, [], 'the player is not restarted: core rescans the URL then and stops while the station is down';
		is $s->sysread(my $buf, 4096), 0, 'the stream ends, so core retries it (StreamingController::_RetryOrNext)';
		is play($H, $client, url => $song->streamUrl, redir => $song->redir), 'relay', 'not marked as failed';
	};
}

# Async::HTTP reads the body right after the headers; if no audio came with them, the non-blocking read
# would block and it hands onStream undef (Scanner::Remote's parsers wait on). Not the end (#39)
subtest 'a station whose first audio comes after its headers keeps playing through the relay' => sub {
	my ($client, $s, $song) = relayed();
	my $http = FakeLyrion::station_http();
	$http->{response} = bless { headers => HTTP::Headers->new }, 'FakeLyrion::Response';
	ok $http->{args}{onStream}->($http, \undef), 'Async::HTTP keeps reading';
	is_deeply $client->{calls}, [], 'the player is not restarted';
	is play($H, $client, url => $song->streamUrl, redir => $song->redir), 'relay', 'not marked as failed';
};

subtest 'a station that is still down when core retries: core keeps retrying through the relay' => sub {
	my ($client, $s, $song) = relayed();
	$client->{streamingSong} = $song;
	$song->{retryData} = { count => 1 };
	my $http = FakeLyrion::station_http();
	$http->{args}{onError}->($http, 'Connection refused');
	is_deeply $client->{calls}, [], 'the player is not restarted';
	is $s->sysread(my $buf, 4096), 0, 'the stream ends, so core retries it later (StreamingController::_willRetry)';
	is play($H, $client, url => $song->streamUrl, redir => $song->redir), 'relay', 'not marked as failed';
};

subtest 'a station that sends no MP3 plays directly' => sub {
	my ($client, $s) = relayed();
	FakeLyrion::feed(FakeLyrion::station_http(), "\x00" x 70_000);
	FakeLyrion::drain($s);
	is_deeply $client->{calls}, [['playlist', 'jump', 0]], 'the player is restarted';
};

# core's scan lets plain http MP3 start before it knows the duration (Scanner::Remote), so a file can look live at first
subtest 'a file (the server sends its length) plays directly before the player gets any of it' => sub {
	my ($client, $s, $song) = relayed();
	FakeLyrion::feed(FakeLyrion::station_http(), "\xff\xfb\x90\x00" . "\x00" x 413, 'Content-Length' => 1_920_000);
	is FakeLyrion::drain($s), '', 'nothing relayed';
	is_deeply $client->{calls}, [['playlist', 'jump', 0]], 'the player is restarted';
	is play($H, $client, url => $song->streamUrl, redir => $song->redir), 'direct', '... and now gets it from core';
};

# TuneIn's playlist can start with an ad (a file) before the station. Jumping to the entry rescans it,
# and the ad comes back under a new URL each time: relayed and refused again, over and over (#35)
subtest 'a file in a playlist entry (TuneIn pre-roll) restarts that same stream, without a rescan' => sub {
	my ($client, $s, $song) = relayed();
	$song->{playlist} = 1;
	$client->{streamingSong} = $song;
	FakeLyrion::feed(FakeLyrion::station_http(), "\xff\xfb\x90\x00" . "\x00" x 413, 'Content-Length' => 1_920_000);
	is_deeply $client->{calls}, [['playlist', 'jump', '+0']], 'restarts the song it has (core then goes on to the playlist\'s next stream)';
	is play($H, $client, url => $song->streamUrl, redir => $song->redir), 'direct', '... which now gets the ad from core';
};

# the player can have the relayed stream's response headers on their way when the restart sends it to the file;
# core takes them for the file's and says go on too early, and squeezelite then waits forever, silent (#44)
subtest 'a player that does not start after the restart is restarted once more' => sub {
	my ($client, $s, $song) = relayed();
	$song->{playlist} = 1;
	$client->{streamingSong} = $song;
	FakeLyrion::feed(FakeLyrion::station_http(), "\xff\xfb\x90\x00" . "\x00" x 413, 'Content-Length' => 1_920_000);
	@$client{qw(waiting bf)} = (1, 0);    # waitingToPlay, nothing in its buffer
	FakeLyrion::fire($client);
	is_deeply $client->{calls}, [['playlist', 'jump', '+0'], ['playlist', 'jump', '+0']], 'restarted again';
	FakeLyrion::fire($client);
	is scalar @{ $client->{calls} }, 2, 'only once';
};

subtest 'a player that starts after the restart is left alone' => sub {
	for my $state ([0, 0, 'plays'], [1, 30_000, 'is getting its stream'], [0, 0, 'was stopped', 1]) {
		my ($waiting, $bf, $what, $stopped) = @$state;
		my ($client, $s, $song) = relayed();
		FakeLyrion::feed(FakeLyrion::station_http(), "\xff\xfb\x90\x00" . "\x00" x 413, 'Content-Length' => 1_920_000);
		@$client{qw(waiting bf paused)} = ($waiting, $bf, $stopped);
		FakeLyrion::fire($client);
		is scalar @{ $client->{calls} }, 1, "not restarted again: it $what";
	}
};

subtest 'a closed station that reports its end later changes nothing' => sub {
	my ($client, $s, $song) = relayed();
	my $http = FakeLyrion::station_http();
	$s->close;
	$s->{station}->close;    # 30 s after the last listener
	$http->{args}{onBody}->($http);
	is play($H, $client, url => $song->streamUrl, redir => $song->redir), 'relay', 'not marked as failed';
};

subtest 'song titles reach each player like core does it' => sub {
	@FakeLyrion::titles = ();
	my ($client, $s) = relayed();    # core holds the stream it plays
	FakeLyrion::feed(FakeLyrion::station_http(), "x" x 1000 . chr(2) . "StreamTitle='A - B';" . "\0" x 12, 'icy-metaint' => 1000);
	is_deeply \@FakeLyrion::titles, [[$client->id, "StreamTitle='A - B';"]], 'core parses the title for the player';
};

subtest 'a player that joins later gets the current title right away' => sub {
	@FakeLyrion::titles = ();
	my ($first, $s, $song) = relayed();
	FakeLyrion::feed(FakeLyrion::station_http(), "x" x 1000 . chr(2) . "StreamTitle='A - B';" . "\0" x 12, 'icy-metaint' => 1000);
	my $late = $c->();
	$H->new({ url => $song->streamUrl, client => $late, song => $song, transcoder => { command => '-' } });
	is_deeply $FakeLyrion::titles[-1], [$late->id, "StreamTitle='A - B';"], 'title sent to the new player';
};

subtest 'a title parser that dies costs no audio and no other player its title' => sub {
	# seen in the spike: core's RadioArtwork dies on a plugin URL (URI->host on spikeradio://)
	my ($first, $s) = relayed();
	my $second = $c->();
	my $s2 = $H->new({ url => $s->{station}{url}, client => $second, song => FakeLyrion::Song->new(url => $s->{station}{url}), transcoder => { command => '-' } });
	@FakeLyrion::titles = ();
	no warnings 'redefine';
	local *Slim::Player::Protocols::HTTP::parseMetadata = sub { die "Can't locate object method host\n" if $_[1] == $first; push @FakeLyrion::titles, $_[1]->id };
	FakeLyrion::feed(FakeLyrion::station_http(), "x" x 1000 . chr(2) . "StreamTitle='A - B';" . "\0" x 12 . "y" x 500, 'icy-metaint' => 1000);
	is $s->{station}{total}, 1500, 'all audio reaches the relay';
	is_deeply \@FakeLyrion::titles, [$second->id], 'the other player gets the title';
};

subtest 'a player still starts when the title parser dies as it joins' => sub {
	my ($first, $s) = relayed();
	FakeLyrion::feed(FakeLyrion::station_http(), "x" x 1000 . chr(2) . "StreamTitle='A - B';" . "\0" x 12, 'icy-metaint' => 1000);
	no warnings 'redefine';
	local *Slim::Player::Protocols::HTTP::parseMetadata = sub { die "Can't locate object method host\n" };
	my $late = eval { $H->new({ url => $s->{station}{url}, client => $c->(), song => FakeLyrion::Song->new(url => $s->{station}{url}), transcoder => { command => '-' } }) };
	isa_ok $late, $RELAY;
};

# a plugin with its own scheme that resolves to a plain stream and leaves the connection to core (like SverigesRadio)
package Plugins::FakeRadio::ProtocolHandler {
	our @ISA = ('Slim::Player::Protocols::HTTPS');
	sub new { 'plugin stream' }
	sub canDirectStreamSong { 0 }
}

subtest 'a live station of a plugin on core HTTPS is relayed' => sub {
	my $W = Plugins::AutoRadioSync::HTTP::wrap('Plugins::FakeRadio::ProtocolHandler');
	my $song = FakeLyrion::Song->new(url => 'https://cdn.test/sr132.mp3?token=' . ++$n, track => 'fakeradio://live/132');
	my $client = $c->();
	FakeLyrion::busy($song, $client);
	my $s = $W->new({ url => 'fakeradio://live/132', client => $client, song => $song, transcoder => { command => '-' } });
	isa_ok $s, $RELAY;
	is $s->{station}{url}, 'fakeradio://live/132', 'the station is the plugin URL, whatever it resolves to';
	is FakeLyrion::station_http()->{args}{request}->uri, $song->streamUrl, '... fetched from the resolved stream';
};

subtest 'everything else of such a plugin plays as the plugin does' => sub {
	my $W = Plugins::AutoRadioSync::HTTP::wrap('Plugins::FakeRadio::ProtocolHandler');
	is play($W, $c->(), track => 'fakeradio://show/7', duration => 3600), 'plugin stream', 'a programme on demand';
	is play($W, $c->(), track => 'fakeradio://live/1', type => 'ogg'), 'plugin stream', 'ogg';
};

# like PlanetRadio: the format comes from the plugin (formatOverride), and some stations are HLS playlists
package Plugins::PlanetLike::ProtocolHandler {
	our @ISA = ('Slim::Player::Protocols::HTTPS');
	sub new { 'plugin stream' }
	sub formatOverride { $_[1]->streamUrl =~ /\.m4a/ ? 'mp4' : 'aac' }
	sub canDirectStreamSong { 0 }
}

subtest 'what a plugin says it plays decides, as in Song::open' => sub {
	my $W = Plugins::AutoRadioSync::HTTP::wrap('Plugins::PlanetLike::ProtocolHandler');
	is play($W, $c->(), track => 'planetlike://kiss', handler => $W, url => 'https://cdn.test/kiss.aac'), 'relay', 'aac';
	is stream($W, $c->(), track => 'planetlike://kiss', handler => $W, url => 'https://cdn.test/kiss.aac')->contentType, 'aac', '... and the relay stream says so';
	is play($W, $c->(), track => 'planetlike://kiss', handler => $W, url => 'https://cdn.test/kiss.m4a'), 'plugin stream', 'mp4 (not ADTS)';
	is play($W, $c->(), track => 'planetlike://absolute', handler => $W, url => 'https://cdn.test/abs/playlist.m3u8'), 'plugin stream', 'an HLS playlist';
};

# keeps its own state on the connection: core calls these on the plugin's stream object, the relay would not
package Plugins::TimesLike::ProtocolHandler { our @ISA = ('Slim::Player::Protocols::HTTPS'); sub readMetaData {} }
package Plugins::VirginLike::ProtocolHandler { our @ISA = ('Slim::Player::Protocols::HTTPS'); sub close {} }
package Plugins::BBCLike::ProtocolHandler { our @ISA = ('IO::Handle'); }
# these compare their handler's class name (docs/plugin-handler-scan.md): a wrapper in front would break them (#31)
package Plugins::RadioParadiseLike::ProtocolHandler { our @ISA = ('Slim::Player::Protocols::HTTPS'); sub parseHeaders {} }
package Plugins::SiriusXMLike::ProtocolHandler { our @ISA = ('Slim::Player::Protocols::HTTP'); sub requestString {} }

for my $h (qw(Plugins::TimesLike::ProtocolHandler Plugins::VirginLike::ProtocolHandler Plugins::BBCLike::ProtocolHandler
	Plugins::RadioParadiseLike::ProtocolHandler Plugins::SiriusXMLike::ProtocolHandler Slim::Player::Protocols::HTTP)) {
	is Plugins::AutoRadioSync::HTTP::wrap($h), undef, "$h is left alone";
}
is Plugins::AutoRadioSync::HTTP::wrap(Plugins::AutoRadioSync::HTTP::wrap('Plugins::FakeRadio::ProtocolHandler')), undef, 'a wrapper is not wrapped again';

subtest 'at startup the relay goes in front of each such plugin, and out again at shutdown' => sub {
	my $PH = 'Slim::Player::ProtocolHandlers';
	$PH->registerHandler(fakeradio => 'Plugins::FakeRadio::ProtocolHandler');
	$PH->registerHandler(timeslike => 'Plugins::TimesLike::ProtocolHandler');
	$PH->registerHandler(lazyradio => 'Plugins::LazyRadio::ProtocolHandler');
	$PH->registerHandler(db => 1);    # core has non-class entries too
	Plugins::AutoRadioSync::Plugin->postinitPlugin;
	ok $PH->handlerForProtocol('lazyradio')->isa('Plugins::LazyRadio::ProtocolHandler') && $PH->handlerForProtocol('lazyradio') ne 'Plugins::LazyRadio::ProtocolHandler',
		'a plugin handler not loaded yet is loaded and relayed too';
	my $w = $PH->handlerForProtocol('fakeradio');
	isnt $w, 'Plugins::FakeRadio::ProtocolHandler', 'fakeradio:// goes through the relay';
	ok $w->isa('Plugins::FakeRadio::ProtocolHandler'), '... and stays the plugin for everything else';
	is +(split /::/, $w)[1], 'FakeRadio', '... also by name: Material Skin shows the plugin named there as the track source';
	ok eval "use $w (); 1", '... and loads the way core loads handlers (tryModuleLoad)' or diag $@;
	is $PH->handlerForProtocol('timeslike'), 'Plugins::TimesLike::ProtocolHandler', 'timeslike:// as before';
	ok +(grep { /^not relaying .*timeslike:\/\/ / } @FakeLyrion::info), '... and the log says so';
	Plugins::AutoRadioSync::Plugin->shutdownPlugin;
	is $PH->handlerForProtocol('fakeradio'), 'Plugins::FakeRadio::ProtocolHandler', 'the plugin\'s handler is back at shutdown';
};

done_testing;

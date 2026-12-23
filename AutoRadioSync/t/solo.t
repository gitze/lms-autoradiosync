#!/usr/bin/perl
# A player alone on a station plays it as core does; the relay takes over when a second one comes,
# and lets go again when only one is left (#50).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use FakeLyrion;

my $root = "$FindBin::Bin/..";
unshift @INC, sub { my $f = $_[1]; return unless $f =~ m{^Plugins/AutoRadioSync/(.+)}; open my $fh, '<', "$root/$1" or return; $fh };
require Plugins::AutoRadioSync::Plugin;
Plugins::AutoRadioSync::Plugin->initPlugin;

my $H     = 'Plugins::AutoRadioSync::HTTP';
my $RELAY = 'Plugins::AutoRadioSync::ProtocolHandler';
my $n     = 0;
my @held;    # core holds the streams it plays

sub player { FakeLyrion::Client->new("p" . ++$n) }
sub station { 'http://radio.test/solo' . ++$n }

# core's _Stream: the song is the player's streaming song, then Song::open asks the handler
sub play {
	my ($client, $url, %song) = @_;
	my $song = $client->{streamingSong} = FakeLyrion::Song->new(url => $url, client => $client, %song);
	delete $client->{stopped};
	return 'direct' if $H->canDirectStreamSong($client, $song);
	my $s = $H->new({ url => $song->currentTrack->url, client => $client, song => $song, transcoder => { command => '-' } });    # as Song::open
	return 'core' unless ref $s && $s->isa($RELAY);
	push @held, $s;
	return $s;
}

# core's restart of a player: it plays its song again (the old stream closes first, StreamingController::_Stream)
sub replay {
	my ($client, $old) = @_;
	$client->{calls} = [];
	$old->close if ref $old;
	return play($client, $client->{streamingSong}->streamUrl);
}

# the relay's connection delivers, with its first metadata block, and the loop runs: the first player joins if no ad plays
sub tick { FakeLyrion::feed(FakeLyrion::station_http(), FakeLyrion::frame() x 40, @_); Plugins::AutoRadioSync::Plugin::_tick() }

subtest 'a player alone on a station: as core' => sub {
	my $a = player();
	is play($a, station()), 'direct', 'direct stream';
	my $b = player();
	no warnings 'redefine';
	local *Slim::Player::Protocols::HTTP::canDirectStreamSong = sub { 0 };
	is play($b, station()), 'core', 'core\'s proxy where it does not stream directly';
	is_deeply [@{$a->{calls}}, @{$b->{calls}}], [], 'nobody restarted';
};

subtest 'a second player on the station: relayed, and the first one restarted once to join it' => sub {
	my $url = station();
	my ($a, $b, $c) = (player(), player(), player());
	play($a, $url);
	my $sb = play($b, $url);
	isa_ok $sb, $RELAY, 'the newcomer';
	tick();
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], 'the first player is restarted';
	is_deeply $b->{calls}, [], 'the newcomer is not';
	my $sa = replay($a);
	isa_ok $sa, $RELAY, 'the first player on its restart';
	is $sa->{station}, $sb->{station}, '... on the same station';
	is_deeply [@{$a->{calls}}, @{$b->{calls}}], [], 'no more restarts';
	isa_ok play($c, $url), $RELAY, 'a third player';
	tick();
	is_deeply [@{$a->{calls}}, @{$b->{calls}}], [], '... restarts nobody';
};

subtest 'the second player leaves: the first one goes back to core' => sub {
	my $url = station();
	my ($a, $b) = (player(), player());
	play($a, $url);
	my $sb = play($b, $url);
	my $sa = replay($a);
	$b->{stopped} = 1; $sb->close;
	is_deeply $a->{calls}, [], 'not at once: a restart of the other one closes its stream too';
	FakeLyrion::fire($sa->{station});
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], 'then the one left is restarted';
	is replay($a, $sa), 'direct', '... and plays the station as core does';
	is_deeply $a->{calls}, [], 'once';
};

subtest 'the other player restarts (a correction): nobody goes back to core' => sub {
	my $url = station();
	my ($a, $b) = (player(), player());
	play($a, $url);
	my $sb = play($b, $url);
	my $sa = replay($a);
	isa_ok replay($b, $sb), $RELAY, 'the restarted one';
	FakeLyrion::fire($sa->{station});
	is_deeply $a->{calls}, [], 'the other one stays';
};

subtest 'the one left is paused: not restarted (that would play it)' => sub {
	my $url = station();
	my ($a, $b) = (player(), player());
	play($a, $url);
	my $sb = play($b, $url);
	my $sa = replay($a);
	$a->{paused} = 1;
	$sb->close;
	FakeLyrion::fire($sa->{station});
	is_deeply $a->{calls}, [], 'left alone';
};

subtest 'a first player that stopped or changed station is not on it any more' => sub {
	my $url = station();
	my ($a, $b, $c) = (player(), player(), player());
	play($a, $url);
	$a->{stopped} = 1;
	is play($b, $url), 'direct', 'after a stop: the next one is alone';
	play($b, station());
	is play($c, $url), 'direct', 'after a change of station: alone';
	is_deeply [@{$a->{calls}}, @{$b->{calls}}], [], 'nobody restarted';
};

subtest 'two players starting at once: the second one finds the first' => sub {
	my $url = station();
	my ($a, $b) = (player(), player());
	is play($a, $url), 'direct', 'the first opens its stream alone';
	isa_ok play($b, $url), $RELAY, 'the second, right after';
	tick();
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], 'the first joins it';
};

subtest 'a newcomer the relay does not take: the first one stays as core plays it' => sub {
	my $url = station();
	my $a = player();
	play($a, $url);
	my $synced = player(); $synced->{synced} = 1;
	is play($synced, $url), 'direct', 'a player in a sync group';
	my $excluded = player(); $FakeLyrion::prefs{ $excluded->id }{exclude} = 1;
	is play($excluded, $url), 'direct', 'an excluded player';
	Plugins::AutoRadioSync::Plugin::_tick();
	is_deeply $a->{calls}, [], 'the first is not restarted';
	isa_ok play(player(), $url), $RELAY, 'a player the relay takes';
	tick();
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], '... still finds the first';
};

subtest 'a paused first player joins when it plays again' => sub {
	my $url = station();
	my ($a, $b) = (player(), player());
	play($a, $url);
	$a->{paused} = 1;
	isa_ok play($b, $url), $RELAY, 'the newcomer';
	tick();
	is_deeply $a->{calls}, [], 'the paused one is not restarted: that would play it';
	$a->{paused} = 0;
	FakeLyrion::notify($a, 'playlist', 'pause', 0);
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], 'on play it is';
	isa_ok replay($a), $RELAY, '... and joins';
	play(player(), $url);
	tick();
	is_deeply $a->{calls}, [], 'a third player does not restart it again';
};

# Lyrion's sync group: one controller, one stream, opened for the first player. It plays on when the others go
sub group {
	my ($url, @c) = @_;
	my $controller = $c[0]->controller;
	$controller->{active} = [@c];
	$_->{controller} = $controller, $_->{synced} = 1 for @c;
	play($c[0], $url, handler => $H);
	$_->{streamingSong} = $c[0]{streamingSong} for @c;
	return @c;
}

# the others leave the group of $client: core stops them (StreamingController::unsync, playerInactive)
sub left {
	my ($client, @gone) = @_;
	$_->{stopped} = 1 for @gone;
	$client->controller->{active} = [$client];
	$_->{synced} = 0 for $client, @gone;
}

subtest 'a group is dissolved with others on the station: the player that plays on joins them' => sub {
	my $url = station();
	my ($a, $b) = group($url, player(), player());
	my ($c, $d) = (player(), player());
	is play($c, $url), 'direct', 'the first one outside the group is alone';
	isa_ok play($d, $url), $RELAY, 'the second one';
	is_deeply $a->{calls}, [], 'the group is left alone';
	left($a, $b);
	delete $b->{controller};
	FakeLyrion::notify($b, 'playlist', 'sync');
	FakeLyrion::notify($a, 'playlist', 'sync');
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], 'the one that plays on is restarted';
	is_deeply $b->{calls}, [], 'the one core stopped is not';
	isa_ok replay($a), $RELAY, '... and joins';
	$a->{streamingSong}{handler} = $H;
	FakeLyrion::notify($a, 'playlist', 'sync');
	is_deeply $a->{calls}, [], 'once';
};

subtest 'a group is dissolved with nobody else on the station: it plays on until somebody comes' => sub {
	my $url = station();
	my ($a, $b) = group($url, player(), player());
	left($a, $b);
	FakeLyrion::notify($a, 'playlist', 'sync');
	is_deeply $a->{calls}, [], 'not restarted';
	isa_ok play($b, $url), $RELAY, 'the player that left starts the station again';
	tick();
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], '... and the other one joins it';
};

subtest 'a group gets smaller: still a group' => sub {
	my $url = station();
	my ($a, $b, $c) = group($url, player(), player(), player());
	play(player(), $url);
	$c->{stopped} = 1;
	$a->controller->{active} = [$a, $b];
	FakeLyrion::notify($a, 'playlist', 'sync');
	is_deeply $a->{calls}, [], 'left alone';
};

subtest 'the others of a group are switched off: the one left joins, whichever it is' => sub {
	my $url = station();
	my ($a, $b) = group($url, player(), player());
	play(player(), $url);
	left($b, $a);
	$a->{power} = 0;
	FakeLyrion::notify($a, 'power', 0);
	is_deeply $b->{calls}, [['playlist', 'jump', 0]], 'restarted';
	is_deeply $a->{calls}, [], 'the one switched off is not';
	my $c = player();
	$c->{streamingSong} = FakeLyrion::Song->new(url => $url, client => $c, handler => $H);
	$c->controller->{active} = [$c];
	FakeLyrion::notify($c, 'power', 1);
	is_deeply $c->{calls}, [], 'nor one switched on: its stream is still opening';
};

subtest 'a group is dissolved while paused: the player joins when it plays again' => sub {
	my $url = station();
	my ($a, $b) = group($url, player(), player());
	play(player(), $url);
	$a->{paused} = 1;
	left($a, $b);
	FakeLyrion::notify($a, 'playlist', 'sync');
	is_deeply $a->{calls}, [], 'not while it is paused: that would play it';
	$a->{paused} = 0;
	FakeLyrion::notify($a, 'playlist', 'pause', 0);
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], 'on play it is restarted';
};

subtest 'a group on a station of a plugin that handles the stream itself: left alone' => sub {
	my $url = station();
	my ($a, $b) = group($url, player(), player());
	play(player(), $url);
	$a->{streamingSong}{handler} = 'Plugins::Other::ProtocolHandler';
	left($a, $b);
	FakeLyrion::notify($a, 'playlist', 'sync');
	is_deeply $a->{calls}, [], 'not restarted';
};

subtest 'a player alone on a station is put into a group: a newcomer does not restart it' => sub {
	my $url = station();
	my $a = player();
	is play($a, $url), 'direct', 'alone';
	group($url, $a, player());
	is play(player(), $url), 'direct', 'the newcomer is alone outside the group';
	Plugins::AutoRadioSync::Plugin::_tick();
	is_deeply $a->{calls}, [], 'the group plays on';
};

# After a direct stream core keeps the URL the player got (a load balancer's host, a token) as the song's streamUrl,
# and a resume or restart opens the same song again; Song::open hands the handler the track's URL (#50, home server)
subtest 'players resumed on a station whose stream URL differs per request: one station' => sub {
	my $station = station();
	my @p = (player(), player(), player());
	my $open = sub { my ($c, $i) = @_; play($c, "http://node-$i.radio.test/christmas?_art=token$i", track => $station) };
	is $open->($p[0], 1), 'direct', 'the first one alone, as core plays it';
	my $s2 = $open->($p[1], 2);
	isa_ok $s2, $RELAY, 'the second one 2.5 s later';
	is $s2->{station}{url}, $station, '... on the station by its URL';
	tick();
	is_deeply $p[0]{calls}, [['playlist', 'jump', 0]], 'the first one joins it';
	isa_ok $open->($p[2], 3), $RELAY, 'the third one';
	isa_ok $open->($p[0], 4), $RELAY, 'the first one on its restart';
};

# TuneIn's Tune.ashx lists one station in several formats; each counts as the station (#48)
subtest 'a TuneIn station: the newcomer takes the entry the first one plays' => sub {
	my $tune = 'http://opml.radiotime.test/Tune.ashx?id=s' . ++$n;
	my @entries = map { FakeLyrion::Song->new(url => "http://node.radio.test/$_$n", type => /aac/ ? 'aac' : 'mp3') } qw(aacp_96 mp3_128);
	$FakeLyrion::playlists{$tune} = \@entries;
	my $open = sub {
		my ($client, $i) = @_;
		my $song = $client->{streamingSong} = FakeLyrion::Song->new(track => $tune, url => $entries[$i]->url, playlist => 1, entry => $entries[$i], client => $client, handler => $H);
		$H->getNextTrack($song, sub { }, sub { });
		return 'direct' if $H->canDirectStreamSong($client, $song);
		return $H->new({ url => $song->streamUrl, client => $client, song => $song, transcoder => { command => '-' } });
	};
	my ($a, $b) = (player(), player());
	is $open->($a, 1), 'direct', 'the first plays core\'s choice as core does';
	my $sb = $open->($b, 0);
	isa_ok $sb, $RELAY, 'the newcomer';
	is $b->{streamingSong}->streamUrl, $entries[1]->url, '... on the entry the first one plays';
	tick();
	is_deeply $a->{calls}, [['playlist', 'jump', '+0']], 'the first is restarted';
	my $sa = $open->($a, 0);    # core plays the next entry on +0
	is $sa->{station}, $sb->{station}, '... and joins the newcomer';
	delete $FakeLyrion::playlists{$tune};
};

# the station drops: the relay closes it, every stream ends, and core retries each player (#56)
sub drop {
	my $station = shift;
	$_->{client}{streamingSong}{retryData} = 1 for values %{ $station->{listeners} };
	$station->{http}{args}{onError}->($station->{http}, 'connect failed');
	ok $station->{closed}, 'the station dropped';
}

subtest 'the station drops: the first retry is not alone, and nobody is restarted' => sub {
	my $url = station();
	my ($a, $b, $c) = (player(), player(), player());
	play($a, $url);
	my $sb = play($b, $url);
	my $sa = replay($a);
	my $sc = play($c, $url);
	drop($sa->{station});
	isa_ok replay($a, $sa), $RELAY, 'the first to retry';
	isa_ok replay($b, $sb), $RELAY, 'the next';
	isa_ok replay($c, $sc), $RELAY, 'the last';
	is_deeply [map { @{ $_->{calls} } } $a, $b, $c], [], 'nobody restarted (a restart rescans the station while it is down)';
};

subtest 'the station drops for a player alone on the relay, or whose partner stopped: it retries as core' => sub {
	my $url = station();
	my ($a, $b) = (player(), player());
	play($a, $url);
	my $sb = play($b, $url);
	my $sa = replay($a);
	drop($sa->{station});
	$b->{stopped} = 1;
	is replay($a, $sa), 'direct', 'the other one stopped meanwhile';
	is_deeply $a->{calls}, [], 'not restarted';
};

# some stations send every new connection an ad first, inside the stream; AdsWizz marks it in the metadata
sub icy { my $m = shift; $m .= "\0" x (-length($m) % 16); chr(length($m) / 16) . $m }
my $AD = icy("StreamTitle='';StreamUrl='';adw_ad='true';durationMilliseconds='27062';insertionType='preroll';");
sub audio { FakeLyrion::feed(FakeLyrion::station_http(), FakeLyrion::frame() x 40 . ($_[0] // chr(0)), 'icy-metaint' => 40 * 417) }    # 1.04 s
sub loop { Plugins::AutoRadioSync::Plugin::_tick() }
# $client plays $sec of the station (squeezelite's play point: [now, when its stream started, elapsed])
sub at { my ($client, $stream, $sec) = @_; my $now = Time::HiRes::time(); $client->{pp} = [$now, $now - ($sec - $stream->{startSec}), $sec - $stream->{startSec}] }

subtest 'the relay gets an ad first: only the newcomer hears it, the first player joins after it' => sub {
	my $url = station();
	my ($a, $b) = (player(), player());
	play($a, $url);
	my $sb = play($b, $url);
	loop();
	is_deeply $a->{calls}, [], 'not before the station says whether it is an ad';
	audio($AD);
	audio() for 1 .. 5;
	FakeLyrion::drain($sb);
	at($b, $sb, 2);
	loop();
	is_deeply $a->{calls}, [], 'not while the ad arrives';
	$a->{paused} = 1; $a->{paused} = 0;
	FakeLyrion::notify($a, 'playlist', 'pause', 0);
	is_deeply $a->{calls}, [], '... nor when it plays again after a pause';
	audio(icy("StreamTitle='A - B';"));    # the ad ends within these 1.04 s, 7.3 s after the start
	audio() for 1 .. 5;
	at($b, $sb, 6);
	loop();
	is_deeply $a->{calls}, [], 'not while the newcomer still hears it';
	delete $b->{pp};
	loop();
	is_deeply $a->{calls}, [], 'nor while it is not known what the newcomer hears';
	at($b, $sb, 7.5);
	loop();
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], 'then it joins';
	my $sa = replay($a);
	isa_ok $sa, $RELAY, 'the first player';
	cmp_ok $sa->{pos}, '>=', 7 * 40 * 417, '... after the ad';

	$b->{stopped} = 1; $sb->close;
	FakeLyrion::fire($sa->{station});
	is_deeply $a->{calls}, [], 'the newcomer leaves: the first one stays, a new connection could bring the ad again';
};

subtest 'only the first player\'s own direct stream had an ad: left alone, it stays on the relay too' => sub {
	my $url = station();
	my ($a, $b) = (player(), player());
	play($a, $url);
	$H->parseMetadata($a, $a->{streamingSong}, "StreamTitle='';adw_ad='true';insertionType='preroll';");
	is_deeply $FakeLyrion::titles[-1], [$a->id, "StreamTitle='';adw_ad='true';insertionType='preroll';"], 'core gets the metadata as before';
	my $sb = play($b, $url);
	tick();
	is_deeply $a->{calls}, [['playlist', 'jump', 0]], 'it joins the newcomer at once';
	my $sa = replay($a);
	$b->{stopped} = 1; $sb->close;
	FakeLyrion::fire($sa->{station});
	is_deeply $a->{calls}, [], 'and stays when that one leaves';
};

subtest 'the newcomer leaves during the ad: the first player is left alone' => sub {
	my $url = station();
	my ($a, $b) = (player(), player());
	play($a, $url);
	my $sb = play($b, $url);
	audio($AD);
	$b->{stopped} = 1; $sb->close;
	audio(icy("StreamTitle='A - B';"));
	loop();
	is_deeply $a->{calls}, [], 'not restarted';
};

done_testing;

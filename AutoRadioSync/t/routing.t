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

my $RELAY = 'Plugins::AutoRadioSync::ProtocolHandler';
my $n = 0;

# what the player ends up with for this song, asked the way Song::open asks
sub play {
	my ($handler, $client, %song) = @_;
	my $song = FakeLyrion::Song->new(url => 'http://radio.test/live' . ++$n, %song);
	return 'direct' if $handler->canDirectStreamSong($client, $song);
	my $s = $handler->new({ url => $song->streamUrl, client => $client, song => $song, transcoder => { command => '-' } });
	return ref $s && $s->isa($RELAY) ? 'relay' : $s;
}

my $H  = 'Plugins::AutoRadioSync::HTTP';
my $c  = sub { FakeLyrion::Client->new('c' . ++$n, @_) };

is play($H, $c->()), 'relay', 'live mp3 radio on a squeezelite is relayed';
is play('Plugins::AutoRadioSync::HTTPS', $c->(), url => 'https://radio.test/live'), 'relay', 'https too';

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

subtest 'players redirected to different servers of one station share a relay' => sub {
	my @s = map {
		my $song = FakeLyrion::Song->new(url => "http://node-$_.radio.test/live", redir => 'http://radio.test/lb');
		$H->new({ url => $song->streamUrl, client => $c->(), song => $song, transcoder => { command => '-' } });
	} 1, 2;
	is $s[0]{station}, $s[1]{station}, 'one station';
	is $s[0]{station}{url}, 'http://radio.test/lb', 'fetched from the URL the user chose';
};

# a relayed player and its stream
sub relayed {
	my $client = $c->();
	my $song = FakeLyrion::Song->new(url => 'http://node.radio.test/fail' . ++$n, redir => "http://radio.test/fail$n");
	my $s = $H->new({ url => $song->streamUrl, client => $client, song => $song, transcoder => { command => '-' } });
	return ($client, $s, $song);
}

subtest 'a station the relay cannot fetch plays directly' => sub {
	my ($client, $s, $song) = relayed();
	FakeLyrion::station_http()->{args}{onError}->(FakeLyrion::station_http(), 'connect timed out');
	is_deeply $client->{calls}, [['playlist', 'jump', 0]], 'the player is restarted';
	is play($H, $client, url => $song->streamUrl, redir => $song->redir), 'direct', '... and now gets the station from core';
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
	my ($client) = relayed();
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

done_testing;

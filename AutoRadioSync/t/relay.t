#!/usr/bin/perl
# Seam 3: the relay stream a player reads (Station + ProtocolHandler->sysread),
# fed through a fake HTTP connection to the station.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use FakeLyrion;

# load Plugins::AutoRadioSync::* from the plugin folder
my $root = "$FindBin::Bin/..";
unshift @INC, sub { my $f = $_[1]; return unless $f =~ m{^Plugins/AutoRadioSync/(.+)}; open my $fh, '<', "$root/$1" or return; $fh };
require Plugins::AutoRadioSync::Plugin;

my $PH  = 'Plugins::AutoRadioSync::ProtocolHandler';
my $url = 'arsync://radio.test/live';
my $frames = sub { join '', map { FakeLyrion::frame($_) } @_ };

subtest 'a player that stops and starts the station again gets audio again' => sub {
	my $p1 = FakeLyrion::Client->new('p1');
	my $first = $PH->new({ url => $url, client => $p1 });
	my $http = FakeLyrion::station_http();
	FakeLyrion::feed($http, $frames->(1 .. 3));
	ok length FakeLyrion::drain($first), 'first stream plays';

	$first->close;
	my $again = $PH->new({ url => $url, client => $p1 });
	FakeLyrion::feed($http, $frames->(4 .. 6));
	ok length FakeLyrion::drain($again), 'second stream plays';
};

subtest 'a player that rejoins while another keeps playing gets audio again' => sub {
	my $url = 'arsync://radio.test/rejoin';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(a1 a2);

	my $s1 = $PH->new({ url => $url, client => $p1 });
	my $http = FakeLyrion::station_http();
	FakeLyrion::feed($http, $frames->(1 .. 200), 'icy-br' => 128);    # ~5.2 s
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];    # p1 has played 2 s

	my $s2 = $PH->new({ url => $url, client => $p2 });
	ok length FakeLyrion::drain($s2), 'p2 joins and plays';

	$s2->close;
	my $again = $PH->new({ url => $url, client => $p2 });
	FakeLyrion::feed($http, $frames->(201 .. 210));
	ok length FakeLyrion::drain($again), 'p2 rejoins and plays';
};

subtest 'a new listener starts on a frame just ahead of where the others play' => sub {
	my $url = 'arsync://radio.test/join';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(j1 j2);

	my $s1 = $PH->new({ url => $url, client => $p1 });
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 200), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# p1 is at 2.0 s; with 0.3 s lead p2 starts at 2.3 s = byte 36800, inside
	# frame 89 (417-byte frames from 1), so its first whole frame is frame 90
	my $audio = FakeLyrion::drain($PH->new({ url => $url, client => $p2 }));
	is substr($audio, 0, 4), pack('C4', 0xFF, 0xFB, 0x90, 0x64), 'starts with a frame header';
	is ord substr($audio, 4, 1), 90, 'first frame is frame 90';
};

subtest 'a player with a start delay starts that much further ahead' => sub {
	my $url = 'arsync://radio.test/startdelay';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(sd1 sd2);
	$FakeLyrion::prefs{sd2}{startDelay} = 200;    # ms, the player's own sync setting

	my $s1 = $PH->new({ url => $url, client => $p1 });
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 200), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# 2.0 s + 0.3 s lead + 0.2 s start delay = byte 40000, inside frame 96: starts on frame 97
	my $audio = FakeLyrion::drain($PH->new({ url => $url, client => $p2 }));
	is ord substr($audio, 4, 1), 97, 'first frame is frame 97';
};

subtest 'an AirPlay bridge without a start delay starts its read-ahead (1 s) further ahead' => sub {
	my $url = 'arsync://radio.test/airplay';
	my ($p1, $ap, $set) = map { FakeLyrion::Client->new($_) } qw(ap1 ap2 ap3);
	$_->{modelName} = 'RaopBridge' for $ap, $set;
	$FakeLyrion::prefs{ap3}{startDelay} = 200;    # set by the user: taken as it is

	my $s1 = $PH->new({ url => $url, client => $p1 });
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 200), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# 2.0 s + 0.3 s lead + 1.0 s read-ahead = 3.3 s: frames last 26.1 ms, so frame 128
	is ord substr(FakeLyrion::drain($PH->new({ url => $url, client => $ap })), 4, 1), 128, 'no start delay: frame 128';
	# 2.0 s + 0.3 s + 0.2 s = 2.5 s: frame 97, as for any player with that start delay
	is ord substr(FakeLyrion::drain($PH->new({ url => $url, client => $set })), 4, 1), 97, 'start delay 200 ms: frame 97';
};

subtest 'an AAC station: a new listener starts on an ADTS frame' => sub {
	my $url = 'arsync://radio.test/aac';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(a1 a2);
	# 96 kbit/s = 12000 B/s; ADTS frames of 300 bytes, tagged 1, 2, ...
	my $adts = sub { join '', map { pack('C7', 0xFF, 0xF1, 0x4C, 0x80, 300 >> 3, ((300 & 7) << 5) | 0x1F, 0xFC) . chr($_ % 256) x 293 } @_ };
	my $s1 = $PH->new({ url => $url, client => $p1 });
	FakeLyrion::feed(FakeLyrion::station_http(), $adts->(1 .. 200), 'icy-br' => 96);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# frames last 1024 / 48000 s = 21.33 ms, whatever the header says about the bitrate:
	# 2.0 s + 0.3 s lead = 107.8 frames, so it starts on the 109th frame
	my $audio = FakeLyrion::drain($PH->new({ url => $url, client => $p2 }));
	is ord substr($audio, 7, 1), 109, 'first frame is frame 109';
};

subtest 'a station that announces the wrong bitrate: the start still matches' => sub {
	my $url = 'arsync://radio.test/liar';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(l1 l2);
	my $s1 = $PH->new({ url => $url, client => $p1 });
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 200), 'icy-br' => 64);    # really 128
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# MP3 frames last 1152 / 44100 s = 26.12 ms: 2.3 s = 88.05 frames, so the 90th frame
	my $audio = FakeLyrion::drain($PH->new({ url => $url, client => $p2 }));
	is ord substr($audio, 4, 1), 90, 'first frame is frame 90';
};

subtest 'players never get ICY metadata' => sub {
	my $url  = 'arsync://radio.test/icy';
	my $s    = $PH->new({ url => $url, client => FakeLyrion::Client->new('m1') });
	my $http = FakeLyrion::station_http();
	my $audio = $frames->(1 .. 4);
	my $meta  = "StreamTitle='X - Y';";
	$meta .= "\0" x (16 - length($meta) % 16);

	# metadata block after every 1000 audio bytes
	my $wire = '';
	for (my $i = 0; $i < length $audio; $i += 1000) {
		$wire .= substr($audio, $i, 1000);
		$wire .= chr(length($meta) / 16) . $meta if $i + 1000 <= length $audio;
	}
	FakeLyrion::feed($http, $wire, 'icy-metaint' => 1000);

	is FakeLyrion::drain($s), $audio, 'audio arrives without metadata';
	is $s->getMetadataFor(undef, $url)->{title}, 'X - Y', 'title comes from the metadata';
};

subtest 'a listener without others starts with headroom behind the live edge' => sub {
	my $url = 'arsync://radio.test/headroom';
	my $first = $PH->new({ url => $url, client => FakeLyrion::Client->new('h1') });
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 400), 'icy-br' => 128);    # 166800 bytes
	$first->close;    # station stays open for a while without listeners

	# bufferSecs 3 + 1 s = 64000 bytes behind 166800: byte 102800 is inside frame 247,
	# so the first whole frame is frame 248
	my $audio = FakeLyrion::drain($PH->new({ url => $url, client => FakeLyrion::Client->new('h2') }));
	is ord substr($audio, 4, 1), 248, 'starts 4 s behind live, on a frame';
};

subtest 'core can stop a stream' => sub {
	my $s = $PH->new({ url => 'arsync://radio.test/stop', client => FakeLyrion::Client->new('st') });
	# Slim::Networking::IO::Select::_remove reads the watcher slot of the handle's glob
	ok eval { my $w = ${*$s}{_ev_r}; 1 }, 'handler is a glob like a socket' or diag $@;
	is $s->{client}->id, 'st', 'its fields still read like a hash';
};

done_testing;

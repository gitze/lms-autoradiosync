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

my $url = 'http://radio.test/live';
my $frames = sub { join '', map { FakeLyrion::frame($_) } @_ };

subtest 'a player that stops and starts the station again gets audio again' => sub {
	my $p1 = FakeLyrion::Client->new('p1');
	my $first = FakeLyrion::tune($url, $p1);
	my $http = FakeLyrion::station_http();
	FakeLyrion::feed($http, $frames->(1 .. 3));
	ok length FakeLyrion::drain($first), 'first stream plays';

	$first->close;
	my $again = FakeLyrion::tune($url, $p1);
	FakeLyrion::feed($http, $frames->(4 .. 6));
	ok length FakeLyrion::drain($again), 'second stream plays';
};

subtest 'a player that rejoins while another keeps playing gets audio again' => sub {
	my $url = 'http://radio.test/rejoin';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(a1 a2);

	my $s1 = FakeLyrion::tune($url, $p1);
	my $http = FakeLyrion::station_http();
	FakeLyrion::feed($http, $frames->(1 .. 200), 'icy-br' => 128);    # ~5.2 s
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];    # p1 has played 2 s

	my $s2 = FakeLyrion::tune($url, $p2);
	ok length FakeLyrion::drain($s2), 'p2 joins and plays';

	$s2->close;
	my $again = FakeLyrion::tune($url, $p2);
	FakeLyrion::feed($http, $frames->(201 .. 210));
	ok length FakeLyrion::drain($again), 'p2 rejoins and plays';
};

subtest 'a new listener starts on a frame just ahead of where the others play' => sub {
	my $url = 'http://radio.test/join';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(j1 j2);

	my $s1 = FakeLyrion::tune($url, $p1);
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 200), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# p1 is at 2.0 s; with 0.3 s lead p2 starts at 2.3 s = byte 36800, inside
	# frame 89 (417-byte frames from 1), so its first whole frame is frame 90
	my $audio = FakeLyrion::drain(FakeLyrion::tune($url, $p2));
	is substr($audio, 0, 4), pack('C4', 0xFF, 0xFA, 0x90, 0x64), 'starts with a frame header';
	is ord substr($audio, 4, 1), 90, 'first frame is frame 90';
};

# 417-byte MP3 frames (128k, 44.1 kHz, stereo, no CRC): 381 bytes of main data after header and side info,
# 1152 / 44100 s each, frame k from (k - 1) * 26.122 ms. A frame's main data begins main_data_begin bytes back
# in the frames before it (bit reservoir); $mdb gives it per frame. Tag in byte 10 on, past the side info in byte 40. A second player joins
# 0.3 s ahead of the first; it reports 1 s played. Returns its first frame, its position and what it got.
my $reservoir = sub {
	my ($name, $mdb, $model) = @_;
	my ($p1, $p2) = map { FakeLyrion::Client->new("$name$_") } 1, 2;
	$p2->{model} = $model;
	my $url = "http://radio.test/$name";
	my $s1 = FakeLyrion::tune($url, $p1);
	FakeLyrion::feed(FakeLyrion::station_http(),
		join('', map { pack('C4n', 0xFF, 0xFB, 0x90, 0x64, $mdb->($_) << 7) . "\0" x 4 . chr($_) x 407 } 1 .. 200), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];
	my $s2 = FakeLyrion::tune($url, $p2);
	my $audio = FakeLyrion::drain($s2);
	$now = Time::HiRes::time();    # a play point from after its stream started
	$p2->{pp} = [$now, $now - 1.0, 1.0];
	return (ord substr($audio, 40, 1), Plugins::AutoRadioSync::Plugin::position($s2), $audio);
};
my $mdbOf = sub { unpack('n', substr($_[0], 417 * $_[1] + 4, 2)) >> 7 };    # main_data_begin of the k-th frame sent (from 0)

# A decoder cannot decode the first frame it gets (its reservoir is missing), nor the next ones while their
# reservoir reaches back before it: libmad drops them, mpg123 plays them padded, 1-2 frames later (#62).
# The relay sends them without main data, as silence for every decoder: elapsed counts from the first frame sent.
subtest 'an MP3 player that cannot decode its first frames gets them blanked; its position counts from the first frame' => sub {
	# frame 1 starts a fresh reservoir. Frame 91 begins 400 bytes back, more than frame 90 holds: 90 and 91 are blanked
	my ($first, $pos, $audio) = $reservoir->('reservoir', sub { $_[0] == 1 ? 0 : $_[0] == 91 ? 400 : 20 });
	is $first, 90, 'first frame is frame 90';
	cmp_ok abs($pos - (89 * 1152 / 44100 + 1.0)), '<', 0.001, 'position: frame 90 + 1 s';
	is_deeply [map { $mdbOf->($audio, $_) } 0 .. 2], [0, 381, 20], 'frames 90, 91 blanked within the reservoir there is; 92 as sent by the station';
	is substr($audio, 6, 30), "\0" x 30, 'no main data in the first';
	is substr($audio, 417 * 2 + 4, 32), pack('n', 20 << 7) . "\0" x 4 . chr(92) x 26, 'frame 92 unchanged';
};

subtest 'an MP3 station where every join loses two frames' => sub {
	# every frame begins 460 bytes back (the spike's test station): both players get two blanked frames first
	my ($first, $pos, $audio) = $reservoir->('fullreservoir', sub { 460 });
	cmp_ok abs($pos - (($first - 1) * 1152 / 44100 + 1.0)), '<', 0.001, 'position: its first frame + 1 s';
	cmp_ok abs(($first - 1) * 1152 / 44100 - 2.3), '<', 0.027, 'first frame 0.3 s ahead of the first player, which counts from frame 1 too';
	is_deeply [map { $mdbOf->($audio, $_) } 0 .. 2], [0, 381, 460], 'two frames blanked, the third as sent';
};

# SqueezePlay drops the first frame it decodes, played and counted nowhere (decode_mad.c: it looks for a Xing header there):
# its elapsed counts from the second frame sent, blanked or not
for my $case (['a Squeezebox Radio', 'baby', 1], ['a Touch', 'fab4', 1], ['SqueezePlay on a computer', 'squeezeplay', 1], ['a Boom', 'boom', 0], ['squeezelite', 'squeezelite', 0]) {
	my ($who, $model, $drops) = @$case;
	subtest "MP3: the position of $who counts from the " . ($drops ? 'second' : 'first') . ' frame' => sub {
		for my $mdb (0, 460) {
			my ($first, $pos) = $reservoir->("drop$model$mdb", sub { $mdb }, $model);
			is $first, 90, 'it starts on the same frame as any player' unless $mdb;
			cmp_ok abs($pos - (($first - 1 + $drops) * 1152 / 44100 + 1.0)), '<', 0.001, $mdb ? 'two frames blanked' : 'no frame blanked';
		}
	};
}

subtest 'a player with a start delay starts that much further ahead' => sub {
	my $url = 'http://radio.test/startdelay';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(sd1 sd2);
	$FakeLyrion::prefs{sd2}{startDelay} = 200;    # ms, the player's own sync setting

	my $s1 = FakeLyrion::tune($url, $p1);
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 200), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# 2.0 s + 0.3 s lead + 0.2 s start delay = byte 40000, inside frame 96: starts on frame 97
	my $audio = FakeLyrion::drain(FakeLyrion::tune($url, $p2));
	is ord substr($audio, 4, 1), 97, 'first frame is frame 97';
};

subtest 'an AirPlay bridge without a start delay starts its read-ahead (1 s) further ahead' => sub {
	my $url = 'http://radio.test/airplay';
	my ($p1, $ap, $set) = map { FakeLyrion::Client->new($_) } qw(ap1 ap2 ap3);
	$_->{modelName} = 'RaopBridge' for $ap, $set;
	$FakeLyrion::prefs{ap3}{startDelay} = 200;    # set by the user: taken as it is

	my $s1 = FakeLyrion::tune($url, $p1);
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 200), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# 2.0 s + 0.3 s lead + 1.0 s read-ahead = 3.3 s: frames last 26.1 ms, so frame 128
	is ord substr(FakeLyrion::drain(FakeLyrion::tune($url, $ap)), 4, 1), 128, 'no start delay: frame 128';
	# 2.0 s + 0.3 s + 0.2 s = 2.5 s: frame 97, as for any player with that start delay
	is ord substr(FakeLyrion::drain(FakeLyrion::tune($url, $set)), 4, 1), 97, 'start delay 200 ms: frame 97';
};

subtest 'an AAC station: a new listener starts on an ADTS frame' => sub {
	my $url = 'http://radio.test/aac';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(a1 a2);
	# 96 kbit/s = 12000 B/s; ADTS frames of 300 bytes, tagged 1, 2, ...
	my $adts = sub { join '', map { pack('C7', 0xFF, 0xF1, 0x4C, 0x80, 300 >> 3, ((300 & 7) << 5) | 0x1F, 0xFC) . chr($_ % 256) x 293 } @_ };
	my $s1 = FakeLyrion::tune($url, $p1);
	FakeLyrion::feed(FakeLyrion::station_http(), $adts->(1 .. 200), 'icy-br' => 96);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# frames last 1024 / 48000 s = 21.33 ms, whatever the header says about the bitrate:
	# 2.0 s + 0.3 s lead = 107.8 frames, and the first player plays from its second frame (below): it starts on the 110th
	my $s2 = FakeLyrion::tune($url, $p2);
	my $audio = FakeLyrion::drain($s2);
	is ord substr($audio, 7, 1), 110, 'first frame is frame 110';
};

# AAC: faad2 (squeezelite, and the server where it converts for a Boom) gives nothing for the first frame. fdk-aac (SqueezePlay)
# gives it, but its limiter holds the sound back by 15 ms. Neither is counted in the elapsed time (#67)
for my $case (['a Squeezebox Radio', 'baby', 0, -0.015], ['a Touch', 'fab4', 0, -0.015], ['SqueezePlay on a computer', 'squeezeplay', 0, -0.015], ['a Boom', 'boom', 1, 0], ['squeezelite', 'squeezelite', 1, 0]) {
	my ($who, $model, $drops, $limiter) = @$case;
	subtest "AAC: the position of $who counts from " . ($drops ? 'the second frame' : '15 ms before the first frame') => sub {
		for (['AAC-LC, 48 kHz', 0x4C, 48000], ['AAC-LC, 44.1 kHz', 0x50, 44100], ['HE-AAC, 48 kHz (24 kHz in its header)', 0x58, 24000]) {
			my ($name, $byte, $rate) = @$_;
			my $p = FakeLyrion::Client->new("aac$model$rate");
			$p->{model} = $model;
			my $s = FakeLyrion::tune("http://radio.test/aac$model$rate", $p);
			FakeLyrion::feed(FakeLyrion::station_http(), join('', map { pack('C7', 0xFF, 0xF1, $byte, 0x80, 300 >> 3, ((300 & 7) << 5) | 0x1F, 0xFC) . chr($_) x 293 } 1 .. 200), 'icy-br' => 96);
			my $first = ord substr(FakeLyrion::drain($s), 7, 1);
			cmp_ok abs($s->{startSec} - (($first - 1 + $drops) * 1024 / $rate + $limiter)), '<', 0.0001, $name;
		}
	};
}

subtest 'a station that announces the wrong bitrate: the start still matches' => sub {
	my $url = 'http://radio.test/liar';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(l1 l2);
	my $s1 = FakeLyrion::tune($url, $p1);
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 200), 'icy-br' => 64);    # really 128
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	# MP3 frames last 1152 / 44100 s = 26.12 ms: 2.3 s = 88.05 frames, so the 90th frame
	my $audio = FakeLyrion::drain(FakeLyrion::tune($url, $p2));
	is ord substr($audio, 4, 1), 90, 'first frame is frame 90';
};

subtest 'a 320 kbit/s station without icy-br keeps about a minute in its buffer' => sub {
	my $s = FakeLyrion::tune('http://radio.test/nobr', FakeLyrion::Client->new('nb'));
	my $http = FakeLyrion::station_http();
	# 320 kbit/s, 44.1 kHz: 1044-byte frames of 26.12 ms; 2700 frames = 70.5 s, fed in 1 s chunks
	my $f320 = sub { join '', map { pack('C4', 0xFF, 0xFB, 0xE0, 0x64) . chr($_ % 256) x 1040 } @_ };
	FakeLyrion::feed($http, $f320->($_ * 38 + 1 .. $_ * 38 + 38)) for 0 .. 70;

	my $st = $s->{station};
	my $kept = $st->liveTime - $st->timeAt($st->byteAt(0));
	cmp_ok $kept, '>', 55, 'more than 55 s in the buffer';
	cmp_ok $kept, '<=', 61, '... and not much more than a minute';
};

# 417-byte frames of 1152 / 44100 s: 15963.28 bytes/s, so the trim is no whole number of bytes (#36)
subtest 'a listener that joins after the buffer trimmed at a fractional rate gets audio' => sub {
	my $url = 'http://radio.test/trimmed';
	my $first = FakeLyrion::tune($url, FakeLyrion::Client->new('tr1'));
	my $http = FakeLyrion::station_http();
	FakeLyrion::feed($http, $frames->($_ * 38 + 1 .. $_ * 38 + 38), 'icy-br' => 128) for 0 .. 70;    # 70.5 s
	$first->close;

	my $st = $first->{station};
	cmp_ok $st->{base}, '>', 0, 'the buffer has trimmed';
	my $s2 = FakeLyrion::tune($url, FakeLyrion::Client->new('tr2'));
	my $audio = FakeLyrion::drain($s2);
	is substr($audio, 0, 4), pack('C4', 0xFF, 0xFA, 0x90, 0x64), 'gets audio, starting with a frame header';
	cmp_ok abs($st->liveTime - 6.5 - $s2->{startSec}), '<', 0.03, 'starts 6.5 s behind live';
	is $st->{base}, int $st->{base}, 'base is a whole byte count';
};

subtest 'players never get ICY metadata' => sub {
	my $url  = 'http://radio.test/icy';
	my $s    = FakeLyrion::tune($url, FakeLyrion::Client->new('m1'));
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
	is_deeply $FakeLyrion::titles[-1], ['m1', "StreamTitle='X - Y';"], 'the title goes to core for the player';
};

subtest 'a listener without others starts with headroom behind the live edge' => sub {
	my $url = 'http://radio.test/headroom';
	my $first = FakeLyrion::tune($url, FakeLyrion::Client->new('h1'));
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 400), 'icy-br' => 128);    # 166800 bytes
	$first->close;    # station stays open for a while without listeners

	# bufferSecs 3 + 1 s, + 2.5 s so an AirPlay bridge joining it later has the audio to start in time (#41):
	# 400 frames are 10.449 s, 6.5 s behind that is byte 63041 (15963.3 bytes/s), inside frame 152: starts on 153
	my $audio = FakeLyrion::drain(FakeLyrion::tune($url, FakeLyrion::Client->new('h2')));
	is ord substr($audio, 4, 1), 153, 'starts 6.5 s behind live, on a frame';
};

# C-3PO (#27) copies Song::open on every newsong: it opens a second stream for a playing player and closes it at once
subtest 'a second stream opened and closed beside a playing one leaves the player on the station' => sub {
	my $url  = 'http://radio.test/probe';
	my $p    = FakeLyrion::Client->new('pr');
	my $s    = FakeLyrion::tune($url, $p);
	my $http = FakeLyrion::station_http();

	# 6 frames (2502 bytes) with a title after every 1000 audio bytes
	my $meta = "StreamTitle='A - B';";
	$meta .= "\0" x (16 - length($meta) % 16);
	my $audio = $frames->(1 .. 6);
	my $wire  = join chr(length($meta) / 16) . $meta, unpack '(a1000)*', $audio;

	FakeLyrion::feed($http, substr($wire, 0, 834), 'icy-metaint' => 1000);    # frames 1 and 2, no title yet
	FakeLyrion::drain($s);

	FakeLyrion::tune($url, $p)->close;
	FakeLyrion::fire($s->{station});    # 30 s later

	FakeLyrion::feed($http, substr($wire, 834));
	is FakeLyrion::drain($s), substr($audio, 834), 'the playing stream still gets audio';
	is_deeply $FakeLyrion::titles[-1], ['pr', "StreamTitle='A - B';"], '... and the titles';
};

# #28: the player stays on the station while any of its streams is open, and the newest open one is what it plays
subtest 'three overlapping streams of one player, closed in any order' => sub {
	for my $order ([0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]) {
		my $url = "http://radio.test/three/@$order";
		my $p   = FakeLyrion::Client->new('three');
		my @s   = map { FakeLyrion::tune($url, $p) } 1 .. 3;
		my $station = $s[0]{station};
		my %open = map { $_ => $s[$_] } 0 .. 2;
		for my $i (@$order) {
			$s[$i]->close;
			delete $open{$i};
			FakeLyrion::fire($station);    # 30 s later
			if (%open) {
				my ($newest) = sort { $b <=> $a } keys %open;
				ok !$station->{closed}, "@$order: after closing $i the station stays open";
				ok $station->{listeners}{three} == $s[$newest], "... and the player plays stream $newest";
			} else {
				ok $station->{closed}, "@$order: after the last one the station closes";
			}
		}
	}
};

# #28: core can drop a stream without close (Song::open when the transcoder command fails)
subtest 'a stream core drops without close does not keep the player on the station' => sub {
	for my $dropped (0, 1, 2) {
		my $url = "http://radio.test/dropped/$dropped";
		my $p   = FakeLyrion::Client->new('drop');
		my @s   = map { FakeLyrion::tune($url, $p) } 1 .. 3;
		my $station = $s[0]{station};
		undef $s[$dropped];
		my @open = grep { $s[$_] } 0 .. 2;
		ok $station->{listeners}{drop} == $s[$open[-1]], "dropped $dropped: the player plays stream $open[-1]";
		$s[$_]->close for reverse @open;
		FakeLyrion::fire($station);
		ok $station->{closed}, "... and once the others close, the station closes";
	}
};

# #29: C-3PO's probe on every newsong opens a stream and closes it unread
subtest 'only a stream that is read logs its join' => sub {
	my $url = 'http://radio.test/joinlog';
	my ($p1, $p2) = map { FakeLyrion::Client->new($_) } qw(jl1 jl2);
	my $s1 = FakeLyrion::tune($url, $p1);
	FakeLyrion::feed(FakeLyrion::station_http(), $frames->(1 .. 200), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	my $now = Time::HiRes::time();
	$p1->{pp} = [$now, $now - 2.0, 2.0];

	local $FakeLyrion::infolog = 1;
	local @FakeLyrion::info;
	my $joins = sub { grep { /^jl2 joins / } @FakeLyrion::info };
	FakeLyrion::tune($url, $p2)->close;
	is scalar $joins->(), 0, 'a stream closed unread logs no join';
	my $s2 = FakeLyrion::tune($url, $p2);
	FakeLyrion::drain($s2);
	FakeLyrion::drain($s2);
	is_deeply [$joins->()], ["jl2 joins $url at 2.300 s"], 'a stream that is read logs it once';
};

subtest 'core can stop a stream' => sub {
	my $s = FakeLyrion::tune('http://radio.test/stop', FakeLyrion::Client->new('st'));
	# Slim::Networking::IO::Select::_remove reads the watcher slot of the handle's glob
	ok eval { my $w = ${*$s}{_ev_r}; 1 }, 'handler is a glob like a socket' or diag $@;
	is $s->{client}->id, 'st', 'its fields still read like a hash';
};

done_testing;

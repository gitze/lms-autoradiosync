#!/usr/bin/perl
# Seam 4: the alignment loop (_tick) against fake players reporting play points.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use FakeLyrion;

my $root = "$FindBin::Bin/..";
unshift @INC, sub { my $f = $_[1]; return unless $f =~ m{^Plugins/AutoRadioSync/(.+)}; open my $fh, '<', "$root/$1" or return; $fh };
require Plugins::AutoRadioSync::Plugin;

my $n  = 0;
my @held;    # core holds the streams it plays

# two players on a fresh station, both started on the first frame
sub pair {
	my $url = 'http://radio.test/loop' . ++$n;
	my ($ref, $p) = map { FakeLyrion::Client->new("$_$n") } qw(ref p);
	my $s1 = FakeLyrion::tune($url, $ref);
	my $s2 = FakeLyrion::tune($url, $p);
	FakeLyrion::feed(FakeLyrion::station_http(), join('', map { FakeLyrion::frame($_) } 1 .. 400), 'icy-br' => 128);
	$s1->{since} -= 10;    # ref is the older listener
	FakeLyrion::drain($_) for $s1, $s2;
	delete $_->{lead} for $s1, $s2;    # both have played for a while: their joins are done (see joined() for a join)
	push @held, $s1, $s2;
	return ($ref, $p, $s1, $s2);
}

# play point as a player reports it: it has played $elapsed s, reported $age s ago
sub report { my ($c, $elapsed, $age) = @_; my $t = Time::HiRes::time() - ($age // 0); $c->{pp} = [$t, $t - $elapsed, $elapsed] }

subtest 'a correction is sent for a real offset (sanity)' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 5.0);
	report($p, 5.0 - $s2->{startSec} + 0.200);    # 200 ms ahead
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;    # eight readings that agree
	is scalar @{ $p->{calls} }, 1, 'one correction';
	is $p->{calls}[0][0], 'pause', 'ahead: pause';
	cmp_ok abs($p->{calls}[0][1] - 0.2), '<', 0.002, 'by 200 ms';
};

subtest 'a play point from before the stream started is ignored' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 5.0);
	# the player rejoined; its last status is still from the old stream
	my $t = $s2->{since} - 0.5;
	$p->{pp} = [$t, $t - 2, 2];
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;
	is_deeply $p->{calls}, [], 'no correction from a stale play point';
};

subtest 'no correction while a player is running dry' => sub {
	for my $dry (qw(p ref)) {
		my ($ref, $p, undef, $s2) = pair();
		report($ref, 5.0);
		report($p, 5.0 - $s2->{startSec} + 0.200);
		($dry eq 'p' ? $p : $ref)->{obf} = 0;    # output buffer empty: it stalls, its position is not reliable
		Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;
		is_deeply $p->{calls}, [], "no correction when $dry runs dry";
	}
};

subtest 'a player far behind (e.g. back from pause) restarts at the others position' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 20.0);
	report($p, 20.0 - $s2->{startSec} - 15);    # 15 s behind
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 4;    # large offsets must hold for 4 readings
	is_deeply $p->{calls}, [['playlist', 'jump', 0]], 'restart its stream';
};

# jumping to its index rescans TuneIn's Tune.ashx, and the ad comes back under a new URL (#40)
subtest 'a player far behind on a playlist entry (TuneIn) restarts the same stream, without a rescan' => sub {
	my ($ref, $p, undef, $s2) = pair();
	$p->{streamingSong} = FakeLyrion::Song->new(url => 'http://radio.test/station', playlist => 1);
	report($ref, 20.0);
	report($p, 20.0 - $s2->{startSec} - 15);    # 15 s behind
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 15;
	is_deeply $p->{calls}, [['playlist', 'jump', '+0']], 'restarts the song it has';
};

subtest 'a reference that stalled catches up; the other player is not held back' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 20.0);
	report($p, 20.0 - $s2->{startSec} + 5);    # the reference stalled 5 s (seen in the spike)
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 15;
	is_deeply $p->{calls}, [], 'the other player plays on';
	is scalar @{ $ref->{calls} }, 1, 'one correction';
	is $ref->{calls}[0][0], 'skip', 'behind: skip';
	cmp_ok abs($ref->{calls}[0][1] - 5), '<', 0.005, 'by 5 s';
};

subtest 'a skip never asks for more than the player holds; the rest comes later (#37)' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 20.0);
	report($p, 20.0 - $s2->{startSec} - 5);    # 5 s behind
	$p->{obf} = 44100 * 8 * 3;    # 3 s left in its output buffer (squeezelite: 8 bytes a frame)
	my $behind = 5;
	for (1 .. 4) {    # time passes between rounds
		$s2->{settle} = 0;
		Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 15;
		last if @{ $p->{calls} } < $_;    # no new correction
		$behind -= $p->{calls}[-1][1];
		report($p, 20.0 - $s2->{startSec} - $behind);    # it skipped that far
	}
	ok @{ $p->{calls} } > 1, 'in several skips';
	is_deeply [grep { $_->[0] ne 'skip' || $_->[1] > 3 - 0.5 } @{ $p->{calls} }], [], 'each leaves 0.5 s in the buffer';
	cmp_ok abs($behind), '<', 0.005, 'together 5 s';

};

subtest 'a player that holds too little to skip, far behind, restarts once (#37)' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 20.0);
	report($p, 20.0 - $s2->{startSec} - 2);    # 2 s behind
	$p->{obf} = 44100 * 8 * 0.3;    # a small buffer that stays small (hardware Squeezebox)
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 15;
	is_deeply $p->{calls}, [['playlist', 'jump', 0]], 'restart its stream instead of staying behind';
};

subtest 'an AirPlay bridge holds 4 bytes a frame (squeeze2raop)' => sub {
	my ($ref, $p, undef, $s2) = pair();
	$p->{modelName} = 'RaopBridge';
	report($ref, 20.0);
	report($p, 20.0 - $s2->{startSec} - 2);
	$p->{obf} = 44100 * 4 * 3;    # 3 s of 16-bit stereo
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 15;
	is scalar @{ $p->{calls} }, 1, 'one correction';
	cmp_ok abs($p->{calls}[0][1] - 2), '<', 0.005, 'skips all 2 s in one go';
};

subtest 'a reference far behind restarts at the other players position' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 20.0);
	report($p, 20.0 - $s2->{startSec} + 15);    # the others would follow it out of the station buffer (spike: restart every 15 s)
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 15;
	is_deeply $p->{calls}, [], 'the other player plays on';
	is_deeply $ref->{calls}, [['playlist', 'jump', 0]], 'restart the reference';
};

# mixed spike (1.1): the native reference stalled 2.5 s; a bridge visited first followed it (a 2 s pause), then
# the reference was skipped against the other native player and the bridge skipped back
subtest 'a stalled reference is corrected before a bridge follows it' => sub {
	for my $round (1 .. 8) {    # the loop visits the listeners in hash order
		my ($ref, $p, $s1, $s2) = pair();
		my $b = FakeLyrion::Client->new("b$n");
		$b->{modelName} = 'RaopBridge';
		my $s3 = FakeLyrion::tune("http://radio.test/loop$n", $b);
		FakeLyrion::drain($s3);
		delete $s3->{lead};
		push @held, $s3;
		report($ref, 20.0);
		report($p, 20.0 - $s2->{startSec} + 2.5);
		report($b, 20.0 - $s3->{startSec} + 2.5);
		Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 4;
		is_deeply $b->{calls}, [], "round $round: the bridge plays on";
		is_deeply [map { $_->[0] } @{ $ref->{calls} }], ['skip'], "round $round: the reference skips";
	}
};

# the mixed spike's four: the native reference, another native player and two bridges, all on one station
sub four {
	my ($ref, $p, $s1, $s2) = pair();
	my @b = map {
		my $b = FakeLyrion::Client->new("b$_$n");
		$b->{modelName} = 'RaopBridge';
		my $s = FakeLyrion::tune("http://radio.test/loop$n", $b);
		FakeLyrion::drain($s);
		delete $s->{lead};
		push @held, $s;
		[$b, $s];
	} 1, 2;
	return ([$ref, $s1], [$p, $s2], @b);
}

# #57, mixed spike: the reference froze 1.2 s and played ~0.9 s behind; the three others paused 0.9 s to follow it
subtest 'a reference that stalled under a second is skipped when all the others agree (#57)' => sub {
	my ($r, @o) = four();
	report($r->[0], 20.0);
	for my $off ((0) x 3, (0.9) x 8) {
		report($_->[0], 20.0 - $_->[1]{startSec} + $off) for @o;
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is_deeply [map { @{ $_->[0]{calls} } } @o], [], 'the others play on';
	is_deeply [map { $_->[0] } @{ $r->[0]{calls} }], ['skip'], 'the reference skips';
	cmp_ok abs($r->[0]{calls}[0][1] - 0.9), '<', 0.005, 'by 0.9 s';
};

subtest 'one player ahead of the others is pulled back, not the reference moved (#57)' => sub {
	my ($r, @o) = four();
	report($r->[0], 20.0);
	report($o[$_][0], 20.0 - $o[$_][1]{startSec} + ($_ ? 0 : 0.9)) for 0 .. 2;    # only the native one is ahead
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;
	is_deeply $r->[0]{calls}, [], 'the reference plays on';
	is_deeply [map { $_->[0] } @{ $o[0][0]{calls} }], ['pause'], 'the one ahead waits';
	is_deeply [map { @{ $_->[0]{calls} } } @o[1, 2]], [], 'the bridges play on';
};

subtest 'two players: the one ahead of a reference that stalled under a second still follows it (#57)' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 20.0);
	report($p, 20.0 - $s2->{startSec} + 0.9);
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;
	is_deeply $ref->{calls}, [], 'the reference plays on';
	is_deeply [map { $_->[0] } @{ $p->{calls} }], ['pause'], 'no third player to tell: it waits';
};

subtest 'a reference that fell behind the ring buffer is restarted, not followed' => sub {
	# seen in the soak test (#12): the reference stalled until it played over 60 s behind live; a
	# restart of the other cannot reach its position, starts on the oldest frame and repeats every 15 s
	my ($ref, $p, $s1, $s2) = pair();
	FakeLyrion::feed(FakeLyrion::station_http(), join('', map { FakeLyrion::frame($_) } 1 .. 3000));    # 89 s more: the start drops out
	my $oldest = $s1->{station}{ft}[0];
	cmp_ok $oldest, '>', 25, 'buffer no longer holds the first 25 s';
	report($ref, 20.0);
	report($p, $oldest + 30 - $s2->{startSec});
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 15;
	is_deeply $p->{calls}, [], 'the player inside the buffer is left alone';
	is_deeply $ref->{calls}, [['playlist', 'jump', 0]], 'the one behind the buffer rejoins it';
};

subtest 'a closed station is freed, also after the loop chose a reference' => sub {
	# soak test (#12): Lyrion kept ~1 MB more after every stop/start, about one station's buffer
	my ($ref, $p, $s1, $s2) = pair();
	report($ref, 5.0);
	report($p, 5.0 - $s2->{startSec});
	Plugins::AutoRadioSync::Plugin::_tick();
	ok $s1->{station}{ref}, 'the loop chose a reference';
	Scalar::Util::weaken(my $station = $s1->{station});
	$_->close for $s1, $s2;
	$station->close;
	@held = grep { $_ != $s1 && $_ != $s2 } @held;    # core drops closed streams
	undef $_ for $s1, $s2;
	@FakeLyrion::http = ();    # Lyrion drops a disconnected request; the fake keeps them all
	ok !defined $station, 'nothing holds the station any more';
};

subtest 'a paused player is left alone' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 5.0);
	report($p, 5.0 - $s2->{startSec} - 2);
	$p->{paused} = 1;
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;
	is_deeply $p->{calls}, [], 'no correction while paused';
};

subtest 'readings that disagree are not acted on' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 5.0);
	for my $off (0.000, -0.391, -1.826, -2.074, -1.512, -0.010, 0.005, -1.900) {    # a burst of bad play points, seen in the spike
		report($p, 5.0 - $s2->{startSec} + $off);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is_deeply $p->{calls}, [], 'no correction';
};

subtest 'a large offset is not acted on before four readings agree' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 20.0);
	report($p, 20.0 - $s2->{startSec} - 2.2);
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 3;
	is_deeply $p->{calls}, [], 'no skip after three';
};

# #53: a player that stalled 2.5 s reads about -2.2 s from the first reading after the stall on (spike)
subtest 'a large offset is corrected once four readings in a row agree' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 20.0);
	for my $off (0.001, -0.002, 0.000, -2.214, -2.205, -2.221, -2.210) {
		report($p, 20.0 - $s2->{startSec} + $off);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is scalar @{ $p->{calls} }, 1, 'one correction';
	is $p->{calls}[0][0], 'skip', 'behind: skip';
	cmp_ok abs($p->{calls}[0][1] - 2.212), '<', 0.005, 'by their median';
};

# squeezelite's elapsed runs on through a stall and then jumps back (#33): one wrong reading
subtest 'a single wrong reading among them holds a large correction back' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 20.0);
	for my $off (-2.214, -2.205, 0.000, -2.210, -2.212, -2.208) {
		report($p, 20.0 - $s2->{startSec} + $off);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is_deeply $p->{calls}, [], 'no correction while the wrong one is among the last four';
	report($p, 20.0 - $s2->{startSec} - 2.209);
	Plugins::AutoRadioSync::Plugin::_tick();
	is scalar @{ $p->{calls} }, 1, 'then one, on four that agree';
};

subtest 'a player restarted far behind is a joiner again: corrected after two agreeing readings (#52)' => sub {
	my ($ref, $p, $s1, $s2) = pair();
	my $url = "http://radio.test/loop$n";
	report($ref, 5.0);    # the station holds 400 frames, 10.4 s: the new stream starts in it
	report($p, 5.0 - $s2->{startSec} - 12);    # a 12 s stall
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 4;
	is_deeply $p->{calls}, [['playlist', 'jump', 0]], 'restart';
	my $s3 = FakeLyrion::tune($url, $p);    # its new stream
	FakeLyrion::drain($s3);
	push @held, $s3;
	for (1 .. 2) {
		report($p, 5.0 + $s1->{startSec} - $s3->{startSec} - 0.070);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is scalar @{ $p->{calls} }, 2, 'a second correction after two readings';
	is $p->{calls}[1][0], 'skip', 'behind: skip';
};

subtest 'noise around zero, as from real TECHO5 players, is not corrected' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 5.0);
	for my $off (0.014, -0.019, 0.004, -0.010, 0.012, 0.011, -0.010, 0.008, -0.015, 0.018, -0.006, 0.013) {    # seen on the server
		report($p, 5.0 - $s2->{startSec} + $off);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is_deeply $p->{calls}, [], 'no correction';
};

# 96 s of readings whose error holds a level for 12 s, then steps by 10-12 ms, as on the home server (#38):
# 8 readings in a row agree, so a 10 ms level passes as significant. A correction moves the real offset as asked.
sub wander {
	my ($ref, $p, $s2, $real) = @_;
	my @jitter = (0.001, -0.002, 0, 0.002, -0.001, 0.001, -0.002, 0, 0.001, 0.002, -0.001);
	my ($i, $seen) = (0, 0);
	for my $level (0, 0.012, 0, 0.012, 0.002, 0.012, 0, 0.010) {
		for (1 .. 12) {
			$s2->{settle} = 0;    # time passes
			report($ref, 5.0);    # both report together, as of now
			report($p, 5.0 - $s2->{startSec} + $real + $level + $jitter[ $i++ % @jitter ]);
			Plugins::AutoRadioSync::Plugin::_tick();
			$real += $_->[0] eq 'pause' ? -$_->[1] : $_->[1] for @{ $p->{calls} }[ $seen .. $#{ $p->{calls} } ];
			$seen = @{ $p->{calls} };
		}
	}
	return $real;
}

# such a player needs a Minimum sync adjustment above its noise, in Lyrion's player settings, as for a sync group (#63)
subtest 'readings that step by 10 ms for seconds at a time cause no corrections at the player\'s minSyncAdjust (#38)' => sub {
	my ($ref, $p, undef, $s2) = pair();
	$FakeLyrion::prefs{ $p->id }{minSyncAdjust} = 20;
	wander($ref, $p, $s2, 0);
	is_deeply $p->{calls}, [], 'no pause, no skip';
};

subtest 'a real 25 ms offset under the same noise is corrected once (#38)' => sub {
	my ($ref, $p, undef, $s2) = pair();
	$FakeLyrion::prefs{ $p->id }{minSyncAdjust} = 20;
	my $real = wander($ref, $p, $s2, 0.025);
	is scalar @{ $p->{calls} }, 1, 'one correction';
	is $p->{calls}[0][0], 'pause', 'ahead: pause';
	cmp_ok abs($real), '<', 0.005, 'and it is in sync after it';
};

# the threshold is Lyrion's, not the plugin's own (#63)
subtest 'an offset above the player\'s minSyncAdjust is corrected, one below it is not' => sub {
	for ([10, 1], [20, 0]) {
		my ($min, $want) = @$_;
		my ($ref, $p, undef, $s2) = pair();
		$FakeLyrion::prefs{ $p->id }{minSyncAdjust} = $min;
		report($ref, 5.0);
		for my $off (0.015, 0.014, 0.016, 0.015, 0.015, 0.014, 0.016, 0.015) {    # a steady 15 ms
			report($p, 5.0 - $s2->{startSec} + $off);
			Plugins::AutoRadioSync::Plugin::_tick();
		}
		is scalar @{ $p->{calls} }, $want, "minSyncAdjust $min ms: " . ($want ? 'corrected' : 'left alone');
		cmp_ok abs($p->{calls}[0][1] - 0.015), '<', 0.002, 'by 15 ms' if $want;
	}
};

subtest 'a real offset under the noise is still found and corrected once' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 5.0);
	for my $off (0.214, 0.181, 0.204, 0.190, 0.212, 0.211, 0.190, 0.198) {    # 200 ms +- noise
		report($p, 5.0 - $s2->{startSec} + $off);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is scalar @{ $p->{calls} }, 1, 'one correction';
	is $p->{calls}[0][0], 'pause', 'ahead: pause';
	cmp_ok abs($p->{calls}[0][1] - 0.200), '<', 0.005, 'by the average, 200 ms';
};

subtest 'a bridge is never the reference while a native player listens' => sub {
	my ($bridge, $echo, $s1, $s2) = pair();    # the bridge joined first
	$bridge->{modelName} = 'RaopBridge';
	report($bridge, 5.0);
	report($echo, 5.0 - $s2->{startSec} + 0.200);    # echo 200 ms ahead of the bridge
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;
	is_deeply $echo->{calls}, [], 'the echo is not moved to the bridge';
	is scalar @{ $bridge->{calls} }, 1, 'the bridge is corrected instead';
	is $bridge->{calls}[0][0], 'skip', 'it is behind: skip';
};

subtest 'a bridge far ahead does not move a native reference' => sub {
	my ($bridge, $native, $s1, $s2) = pair();
	$bridge->{modelName} = 'RaopBridge';
	report($native, 20.0 - $s2->{startSec});
	report($bridge, 20.0 + 5);    # 5 s ahead: its play point is the less exact one
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 15;
	is_deeply $native->{calls}, [], 'the native reference plays on';
	is $bridge->{calls}[0][0], 'pause', 'the bridge waits for it';
};

# what the admin page shows for the pair's station
sub shown {
	require Plugins::AutoRadioSync::Settings;
	my ($p) = @_;
	my ($st) = grep { grep { $_->{name} eq $p->name } @{ $_->{players} } } @{ Plugins::AutoRadioSync::Settings->handler(undef, {})->{stations} };
	return { map { $_->{name} => $_ } @{ $st->{players} } };
}

subtest 'admin page: offset and corrections per player' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 5.0);
	report($p, 5.0 - $s2->{startSec} + 0.004);    # 4 ms ahead: below minSyncAdjust, left alone
	Plugins::AutoRadioSync::Plugin::_tick();
	is shown($p)->{ $p->name }{offset}, undef, 'still measuring after one reading';
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 7;
	my $show = shown($p);
	is $show->{ $p->name }{offset}, 4, 'offset in ms, averaged';
	is $show->{ $p->name }{corrections}, 0, 'no correction yet';
	ok $show->{ $ref->name }{ref}, 'the other one is the reference';

	report($p, 5.0 - $s2->{startSec} + 0.200);
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;
	$show = shown($p);
	is $show->{ $p->name }{corrections}, 1, 'one correction counted';
	is $show->{ $p->name }{offset}, undef, 'measuring again after the correction';
};

subtest 'a step in the offset (a short stall) is corrected in one go, not by the average across the step' => sub {
	my ($ref, $p, undef, $s2) = pair();
	report($ref, 5.0);
	for my $off (-0.007, -0.007, -0.008, -0.379, -0.382, -0.383, -0.382, -0.382) {    # seen in the spike after a 0.4 s stall
		report($p, 5.0 - $s2->{startSec} + $off);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is scalar @{ $p->{calls} }, 1, 'one correction';
	is $p->{calls}[0][0], 'skip', 'behind: skip';
	cmp_ok abs($p->{calls}[0][1] - 0.382), '<', 0.005, 'by the new offset, 382 ms';
};

# $p joins a station another player has played for 2 s, as in t/relay.t; returns the reference and both streams.
# It played just before (a station change, a resume), or with $idle s ago
sub joined {
	my ($p, $idle, $at) = @_;
	no warnings "once"; $Plugins::AutoRadioSync::ProtocolHandler::lastRead{ $p->id } = Time::HiRes::time() - ($idle // 0);
	my $url = 'http://radio.test/join' . ++$n;
	my $ref = FakeLyrion::Client->new("jref$n");
	my $s1 = FakeLyrion::tune($url, $ref);
	FakeLyrion::feed(FakeLyrion::station_http(), join('', map { FakeLyrion::frame($_) } 1 .. 400), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	report($ref, $at // 2.0);    # the station holds 400 frames, 10.4 s
	my $s2 = FakeLyrion::tune($url, $p);
	FakeLyrion::drain($s2);
	push @held, $s1, $s2;
	return ($ref, $s1, $s2);
}

# the loop's readings of a joiner that plays $off s from its reference (negative: behind)
sub lands {
	my ($ref, $p, $s1, $s2, $off) = @_;
	report($ref, 5.0);
	report($p, 5.0 + $s1->{startSec} - $s2->{startSec} + $off);
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;
}

# how far ahead of its reference a player starts
sub lead { my ($s1, $s2) = @_; $s2->{joins} - Plugins::AutoRadioSync::Plugin::position($s1) }

# #41: a player's start-up time is its own (AirPlay bridge ~1.7 s, piCorePlayer ~0.4 s) and the same from join to join
subtest 'a player starts as far ahead as its last join showed it needs (#41)' => sub {
	my $p = FakeLyrion::Client->new('learn1');
	my ($ref, $s1, $s2) = joined($p);
	cmp_ok abs(lead($s1, $s2) - 0.3), '<', 0.005, 'first join: 0.3 s ahead';
	lands($ref, $p, $s1, $s2, -0.200);
	is $p->{calls}[0][0], 'skip', 'landed 200 ms behind: skipped';

	(undef, $s1, $s2) = joined($p);
	cmp_ok abs(lead($s1, $s2) - 0.5), '<', 0.005, 'next join: 0.5 s ahead';
};

subtest 'an AirPlay bridge learns its start-up too, from its read-ahead (#41)' => sub {
	my $p = FakeLyrion::Client->new('learn2');
	$p->{modelName} = 'RaopBridge';
	my ($ref, $s1, $s2) = joined($p);
	cmp_ok abs(lead($s1, $s2) - 1.3), '<', 0.005, 'first join: lead + read-ahead';
	lands($ref, $p, $s1, $s2, -0.636);    # 1-Wohnzimmer at home

	(undef, $s1, $s2) = joined($p);
	cmp_ok abs(lead($s1, $s2) - 1.936), '<', 0.005, 'next join: 1.936 s ahead';
};

subtest 'later joins move the learnt start-up halfway: one slow start does not swing it (#41)' => sub {
	my $p = FakeLyrion::Client->new('learn3');
	my ($ref, $s1, $s2) = joined($p);
	lands($ref, $p, $s1, $s2, -0.200);    # learnt 0.5 s
	($ref, $s1, $s2) = joined($p);
	lands($ref, $p, $s1, $s2, +0.100);    # started 100 ms early this time
	(undef, $s1, $s2) = joined($p);
	cmp_ok abs(lead($s1, $s2) - 0.45), '<', 0.005, 'halfway: 0.45 s ahead';
};

subtest 'only the first reading after a join is learnt, and never one of seconds (#41)' => sub {
	my $p = FakeLyrion::Client->new('learn4');
	my ($ref, $s1, $s2) = joined($p);
	lands($ref, $p, $s1, $s2, -0.008);    # landed fine: nothing to correct, still learnt
	is_deeply $p->{calls}, [], 'no correction';
	lands($ref, $p, $s1, $s2, -0.300);    # a stall later on is no start-up
	(undef, $s1, $s2) = joined($p);
	cmp_ok abs(lead($s1, $s2) - 0.308), '<', 0.005, 'learnt from the first reading only: 0.308 s';

	my $q = FakeLyrion::Client->new('learn5');
	($ref, $s1, $s2) = joined($q);
	report($ref, 20.0);
	report($q, 20.0 + $s1->{startSec} - $s2->{startSec} - 15);    # 15 s behind: no start-up, something went wrong
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 15;
	(undef, $s1, $s2) = joined($q);
	cmp_ok abs(lead($s1, $s2) - 0.3), '<', 0.005, 'not learnt: 0.3 s again';
};

# home: players join 5 s apart and each was corrected 7-11 s after its join; its first readings already agree
# (spike: -412, -412, -412 ... and -101, -102, -102 ms from the first one on)
subtest 'a joiner is corrected after its first two readings, if they agree' => sub {
	my $p = FakeLyrion::Client->new('fast1');
	my ($ref, $s1, $s2) = joined($p);
	report($ref, 5.0);
	for my $off (-0.145, -0.145) {
		report($p, 5.0 + $s1->{startSec} - $s2->{startSec} + $off);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is scalar @{ $p->{calls} }, 1, 'one correction after two readings';
	is $p->{calls}[0][0], 'skip', 'behind: skip';
	cmp_ok abs($p->{calls}[0][1] - 0.145), '<', 0.002, 'by their median';
};

subtest 'a joiner whose first reading is off is corrected once the next two agree' => sub {
	my $p = FakeLyrion::Client->new('fast6');
	my ($ref, $s1, $s2) = joined($p);
	report($ref, 5.0);
	for my $off (0.357, 0.042, 0.045) {    # spike: the first reading 0.3 s after the start was off
		report($p, 5.0 + $s1->{startSec} - $s2->{startSec} + $off);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is scalar @{ $p->{calls} }, 1, 'one correction after three readings';
	is $p->{calls}[0][0], 'pause', 'ahead: pause';
	cmp_ok abs($p->{calls}[0][1] - 0.0435), '<', 0.002, 'by the two that agree';
};

subtest 'a joiner whose readings disagree waits for the usual eight' => sub {
	my $p = FakeLyrion::Client->new('fast2');
	my ($ref, $s1, $s2) = joined($p);
	report($ref, 5.0);
	for my $off (-0.145, -0.090, -0.146) {    # neighbours 55 ms apart: no early correction
		report($p, 5.0 + $s1->{startSec} - $s2->{startSec} + $off);
		Plugins::AutoRadioSync::Plugin::_tick();
	}
	is_deeply $p->{calls}, [], 'no correction yet';
};

subtest 'only a joiner is corrected early: later on a step needs the usual readings' => sub {
	my $p = FakeLyrion::Client->new('fast3');
	my ($ref, $s1, $s2) = joined($p);
	lands($ref, $p, $s1, $s2, 0);    # landed in sync
	report($p, 5.0 + $s1->{startSec} - $s2->{startSec} - 0.145);    # a stall later
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 3;
	is_deeply $p->{calls}, [], 'no correction after three readings';
};

subtest 'a joiner seconds off failed to start and is not corrected early' => sub {
	my $p = FakeLyrion::Client->new('fast4');
	my ($ref, $s1, $s2) = joined($p);
	report($ref, 20.0);
	report($p, 20.0 + $s1->{startSec} - $s2->{startSec} - 4.4);
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 3;
	is_deeply $p->{calls}, [], 'no correction after three readings';
};

subtest 'a native joiner that lands over a second ahead is the one moved, not the reference' => sub {
	my $p = FakeLyrion::Client->new('fast5');
	my ($ref, $s1, $s2) = joined($p);
	report($ref, 5.0);
	report($p, 5.0 + $s1->{startSec} - $s2->{startSec} + 1.5);
	Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 3;
	is_deeply $ref->{calls}, [], 'the reference plays on';
	is $p->{calls}[0][0], 'pause', 'the joiner waits';
};

# DENON switched on at home: 2.5 s behind (docs/adr/0001); the spike's bridge: 1.15 s
subtest 'a join that missed by over a second is learnt and fixed after two agreeing readings (#41)' => sub {
	my $p = FakeLyrion::Client->new('learn7');
	$p->{modelName} = 'RaopBridge';
	my ($ref, $s1, $s2) = joined($p, 60);
	report($ref, 20.0);
	report($p, 20.0 + $s1->{startSec} - $s2->{startSec} - 1.2);
	Plugins::AutoRadioSync::Plugin::_tick();
	is $FakeLyrion::prefs{learn7}{lateCold}, undef, 'one reading: not yet';
	Plugins::AutoRadioSync::Plugin::_tick();
	is $p->{calls}[0][0], 'skip', 'skipped';
	(undef, $s1, $s2) = joined($p, 60);
	cmp_ok abs(lead($s1, $s2) - 2.5), '<', 0.005, 'next idle join: 2.5 s ahead';
};

# an AirPlay bridge that was idle sets up its speaker's session first (docs/adr/0001): 1-Wohnzimmer at home
subtest 'a join after the player was idle is learnt apart from one straight after it played (#41)' => sub {
	my $p = FakeLyrion::Client->new('learn6');
	$p->{modelName} = 'RaopBridge';
	my ($ref, $s1, $s2) = joined($p, 60);
	lands($ref, $p, $s1, $s2, -0.421);    # switched on: learnt 1.721 s for idle starts

	(undef, $s1, $s2) = joined($p);
	cmp_ok abs(lead($s1, $s2) - 1.3), '<', 0.005, 'played just before: lead + read-ahead, as before';
	(undef, $s1, $s2) = joined($p, 60);
	cmp_ok abs(lead($s1, $s2) - 1.721), '<', 0.005, 'idle again: 1.721 s ahead';
};

# spike: a bridge needs ~4.5 s of audio before it plays; with the others 3.3 s behind live it landed 1.15 s
# behind whatever its lead. Learning from that pushed its lead to 5.3 s, still 1.12 s behind
subtest 'a join without the data to start on time is not learnt from (#41)' => sub {
	my $p = FakeLyrion::Client->new('learn8');
	my ($ref, $s1, $s2) = joined($p, 0, 8.0);    # 2.1 s ahead of live after its lead: under bufferSecs (3 s)
	lands($ref, $p, $s1, $s2, -0.200);
	is $p->{calls}[0][0], 'skip', 'skipped';
	(undef, $s1, $s2) = joined($p);
	cmp_ok abs(lead($s1, $s2) - 0.3), '<', 0.005, 'not learnt: 0.3 s again';

	my $b = FakeLyrion::Client->new('learn9');
	$b->{modelName} = 'RaopBridge';
	($ref, $s1, $s2) = joined($b, 0, 5.0);    # 4.1 s ahead after 1.3 s: enough for a squeezelite, not for a bridge
	lands($ref, $b, $s1, $s2, -0.500);    # as 1-Wohnzimmer at home
	(undef, $s1, $s2) = joined($b);
	cmp_ok abs(lead($s1, $s2) - 1.3), '<', 0.005, 'bridge not learnt: 1.3 s again';
};

# core stops a player that joins a sync group, but leaves its old stream open
subtest 'a player a sync group takes from the relay is left to the group' => sub {
	for my $took (qw(p ref)) {
		my ($ref, $p, undef, $s2) = pair();
		my ($gone, $left) = $took eq 'p' ? ($p, $ref) : ($ref, $p);
		my $station = $s2->{station};
		report($ref, 20.0);
		report($p, 20.0 - $s2->{startSec} - 15);    # the group plays elsewhere: seconds off
		$gone->{synced} = $gone->{paused} = 1;
		Plugins::AutoRadioSync::Plugin::_tick();
		ok $station->{listeners}{ $gone->id }, "$took: a paused group is not looked at: it joins the others when it plays again";
		$gone->{paused} = 0;
		Plugins::AutoRadioSync::Plugin::_tick() for 1 .. 8;
		is_deeply $_->{calls}, [], "$took: no correction of " . $_->name for $gone, $left;
		is_deeply [keys %{ $station->{listeners} }], [$left->id], 'only the other one is on the relay';
	}
};

subtest 'a sync group that took a player and stopped does not keep the station open' => sub {
	my (undef, $p, undef, $s2) = pair();
	$p->{synced} = $p->{stopped} = 1;
	Plugins::AutoRadioSync::Plugin::_tick();
	ok !$s2->{station}{listeners}{ $p->id }, 'released';
};

done_testing;

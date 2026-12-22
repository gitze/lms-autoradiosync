#!/usr/bin/perl
# replay.pl <StreamingController.pm of Lyrion> <trace> <minSyncAdjust ms>: plays reading errors (traces.py) through core's own
# _CheckSync and through the plugin's _tick, one reading a second. Column n of the trace is player n+1; player 1 has none.
# A correction moves the player's real offset as asked, the error stays. Reports the corrections and the real offsets.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../../AutoRadioSync/t/lib";
use Time::HiRes;
use FakeLyrion;
my $clock = 1e9;
{ no warnings 'redefine'; *Time::HiRes::time = sub () { $clock } }    # instead of FakeLyrion's
my $root = "$FindBin::Bin/../../AutoRadioSync";
unshift @INC, sub { my $f = $_[1]; return unless $f =~ m{^Plugins/AutoRadioSync/(.+)}; open my $fh, '<', "$root/$1" or return; $fh };
require Plugins::AutoRadioSync::Plugin;

my ($core, $trace, $min) = @ARGV;
open my $fh, '<', $trace or die "$trace: $!";
my @err = map { [0, map { $_ / 1000 } split] } <$fh>;

# core's _CheckSync, cut from the file as it is
open $fh, '<', $core or die "$core: $!";
my ($src) = join('', <$fh>) =~ /^(use constant CHECK_SYNC_INTERVAL.*?^sub _CheckSync \{.*?^\})/ms or die 'no _CheckSync';
{ no warnings 'once'; *main::SB1SLIMP3SYNC = sub () { 0 }; }
eval "package Core; use Slim::Utils::Prefs; my \$prefs = preferences('server'); my \$synclog = Slim::Utils::Log::logger('player.sync'); $src 1" or die $@;
{ no warnings 'once'; *FakeLyrion::Client::isPlayer = sub { 1 }; *FakeLyrion::Client::playPoint = sub { $_[0]{pp} } }

sub run {
	my ($name, $players, $step) = @_;
	my @real = (0) x @$players;
	my @seen = (0) x @$players;
	my ($n, $skips, $moved, $undone, $off) = (0, 0, 0, 0, 0);
	my @last;
	for my $e (@err) {
		$clock++;
		for my $i (0 .. $#$players) {
			my $p = $players->[$i];
			my $apparent = $p->{t0} - $real[$i] - ($e->[$i] // 0);
			$p->{pp} = [$clock, $apparent, $clock - $apparent];
		}
		$step->();
		for my $i (0 .. $#$players) {
			my $calls = $players->[$i]{calls};
			for my $c (@$calls[ $seen[$i] .. $#$calls ]) {
				my $d = $c->[0] eq 'pause' ? -$c->[1] : $c->[1];
				$real[$i] += $d; $n++; $skips++ if $d > 0; $moved += $d;
				my $l = $last[$i];
				$undone++ if $l && $l->[1] * $d < 0 && $clock - $l->[0] <= 60;
				$last[$i] = [$clock, $d];
			}
			$seen[$i] = @$calls;
		}
		my ($lo, $hi) = (sort { $a <=> $b } @real)[0, -1];
		$off++ if $hi - $lo > 0.005;
	}
	printf "%-5s minSyncAdjust %2d ms: %4d corrections (%d skips, %d pauses), %d undo the last one within 60 s, players over 5 ms apart %2.0f %% of the time, group moved %+.2f s\n",
		$name, $min, $n, $skips, $n - $skips, $undone, 100 * $off / @err, $real[0];
}

my $players = @{ $err[0] };
sub players { my $k = shift; map { my $c = FakeLyrion::Client->new("$k$_"); $FakeLyrion::prefs{ $c->id }{minSyncAdjust} = $min; $c } 1 .. $players }

my @c = players('core');
$_->{t0} = $clock for @c;
my $group = bless { players => \@c, nextCheckSyncTime => 0 }, 'Core';
run('core', \@c, sub { $group->_CheckSync });

my @a = players('ars');
my @s = map { FakeLyrion::tune('http://radio.test/replay', $_) } @a;
FakeLyrion::feed(FakeLyrion::station_http(), join('', map { FakeLyrion::frame($_) } 1 .. 400), 'icy-br' => 128);
$s[0]{since} -= 10;
FakeLyrion::drain($_) for @s;
delete $_->{lead} for @s;
$a[$_]{t0} = $clock + $s[$_]{startSec} for 0 .. $#a;    # all at the same station position
run('ARS', \@a, sub { Plugins::AutoRadioSync::Plugin::_tick() });

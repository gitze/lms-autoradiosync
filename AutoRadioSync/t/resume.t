#!/usr/bin/perl
# Pause, then play: a relay listener rejoins the station's current position at once.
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

my $n  = 0;
my @held;    # core holds the streams it plays

# $k players listening to a fresh station
sub listeners {
	my $k   = shift;
	my $url = 'http://radio.test/resume' . ++$n;
	my @c   = map { FakeLyrion::Client->new("p$_-$n") } 1 .. $k;
	push @held, FakeLyrion::tune($url, $_) for @c;
	return @c;
}

subtest 'play after pause with others listening: restart at their position' => sub {
	my ($x, $y) = listeners(2);
	FakeLyrion::notify($y, 'playlist', 'pause', 1);
	is_deeply $y->{calls}, [], 'pausing does nothing';
	FakeLyrion::notify($y, 'playlist', 'pause', 0);
	is_deeply $y->{calls}, [['playlist', 'jump', 0]], 'resuming reopens its stream';
	is_deeply $x->{calls}, [], 'the other player is left alone';
};

# jumping to its index rescans TuneIn's Tune.ashx, and the ad comes back under a new URL (#40)
subtest 'play after pause on a playlist entry (TuneIn): restart the same stream, without a rescan' => sub {
	my ($x, $y) = listeners(2);
	$y->{streamingSong} = FakeLyrion::Song->new(url => 'http://radio.test/station', playlist => 1);
	FakeLyrion::notify($y, 'playlist', 'pause', 0);
	is_deeply $y->{calls}, [['playlist', 'jump', '+0']], 'restarts the song it has';
};

# core's rebuffer after an output underrun pauses the player without a notification; only its resume is notified
subtest 'back from a rebuffer with others listening: restart at their position' => sub {
	my ($x, $y) = listeners(2);
	FakeLyrion::notify($y, 'playlist', 'pause', 0);
	is_deeply $y->{calls}, [['playlist', 'jump', 0]], 'the stalled player reopens its stream';
	is_deeply $x->{calls}, [], 'the other player is left alone';
};

subtest 'play after pause alone: carry on where it paused' => sub {
	my ($x) = listeners(1);
	FakeLyrion::notify($x, 'playlist', 'pause', 0);
	is_deeply $x->{calls}, [], 'no restart';
};

subtest 'a player not on the relay is left alone' => sub {
	listeners(2);
	my $other = FakeLyrion::Client->new('direct');
	FakeLyrion::notify($other, 'playlist', 'pause', 0);
	is_deeply $other->{calls}, [], 'no restart';
};

subtest 'shutdown unsubscribes' => sub {
	Plugins::AutoRadioSync::Plugin->shutdownPlugin;
	my (undef, $y) = listeners(2);
	FakeLyrion::notify($y, 'playlist', 'pause', 0);
	is_deeply $y->{calls}, [], 'no restart after shutdown';
};

done_testing;

#!/usr/bin/perl
# Seam 5: the timed start of a joining player (#51). Core starts a lone player as soon as its buffer is ready;
# a joiner instead buffers with autostart off and is started at the moment its reference plays the joiner's
# first byte, as core starts the players of a sync group (StreamingController::_syncStart).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use FakeLyrion;

my $root = "$FindBin::Bin/..";
unshift @INC, sub { my $f = $_[1]; return unless $f =~ m{^Plugins/AutoRadioSync/(.+)}; open my $fh, '<', "$root/$1" or return; $fh };
require Plugins::AutoRadioSync::Plugin;
my $coreStat = $Slim::Networking::Slimproto::message_handlers{STAT};
Plugins::AutoRadioSync::Plugin->initPlugin;

my $n = 0;
my @held;    # core holds the streams it plays

# play point as a player reports it: it has played $elapsed s
sub report { my ($c, $elapsed) = @_; my $t = Time::HiRes::time(); $c->{pp} = [$t, $t - $elapsed, $elapsed] }

# $p, which played just before, joins a station its reference has played for $at s (2 by default); returns the reference and both streams
sub joined {
	my ($p, $at) = @_;
	no warnings 'once'; $Plugins::AutoRadioSync::ProtocolHandler::lastRead{ $p->id } = Time::HiRes::time();
	my $url = 'http://radio.test/timed' . ++$n;
	my $ref = FakeLyrion::Client->new("tref$n");
	my $s1 = FakeLyrion::tune($url, $ref);
	FakeLyrion::feed(FakeLyrion::station_http(), join('', map { FakeLyrion::frame($_) } 1 .. 400), 'icy-br' => 128);
	FakeLyrion::drain($s1);
	report($ref, $at // 2.0);    # the station holds 400 frames, 10.4 s
	my $s2 = FakeLyrion::tune($url, $p);
	FakeLyrion::drain($s2);
	push @held, $s1, $s2;
	return ($ref, $s1, $s2);
}

# when the joiner should start: as its reference reaches its first byte
sub due { my ($s1, $s2) = @_; Time::HiRes::time() + $s2->{startSec} - Plugins::AutoRadioSync::Plugin::position($s1) }

sub startAt { my $c = shift; my ($call) = grep { $_->[0] eq 'startAt' } @{ $c->{calls} }; $call && $call->[1] }

subtest 'a joiner buffers without starting: core streams it with autostart off, as for a fade-in' => sub {
	my $p = FakeLyrion::Client->new('t1');
	joined($p);
	my $fade = $p->controller->{fadeIn};
	ok $fade && $fade > 0 && $fade < 1, 'a fade-in under a second: autostart off, and no fade (whole seconds)';
};

subtest 'when its buffer is ready it starts as its reference plays its first byte' => sub {
	my $p = FakeLyrion::Client->new('t2');
	my ($ref, $s1, $s2) = joined($p);
	my $due = due($s1, $s2);
	FakeLyrion::stat($p, 'STMl');
	is_deeply $p->{stat}, ['STMt'], 'core gets a heartbeat: it waits for the start (STMs) as with autostart';
	ok $p->{bufferReady}, 'the player counts as buffer-ready, as core marks it';
	cmp_ok abs(startAt($p) - $due), '<', 0.005, 'started at that moment';
	cmp_ok startAt($p) - Time::HiRes::time(), '>', 0.1, 'which is still to come';
	ok !$p->controller->{fadeIn}, 'the fade-in is gone again';
};

subtest 'its output and start delays are taken off its start time' => sub {
	my $p = FakeLyrion::Client->new('t3');
	$FakeLyrion::prefs{t3} = { playDelay => 100, startDelay => 50 };
	my ($ref, $s1, $s2) = joined($p);
	my $due = due($s1, $s2);
	FakeLyrion::stat($p, 'STMl');
	cmp_ok abs(startAt($p) - ($due - 0.150)), '<', 0.005, '150 ms earlier';
};

# it drops the first MP3 frame it decodes (relay.t): what it plays first is the second one
subtest 'a Squeezebox Radio starts as its reference plays the second frame it got' => sub {
	my $p = FakeLyrion::Client->new('tradio');
	$p->{model} = 'baby';
	my ($ref, $s1, $s2) = joined($p);
	my $second = $s2->{station}->timeAt($s2->{start}) + 1152 / 44100;
	my $due = Time::HiRes::time() + $second - Plugins::AutoRadioSync::Plugin::position($s1);
	FakeLyrion::stat($p, 'STMl');
	cmp_ok abs(startAt($p) - $due), '<', 0.005, 'started at that moment';
};

# spike: squeezelite starts writing at its start time, behind its output buffer (PulseAudio there: 0.26-0.39 s)
subtest 'what it learnt it plays late is taken off too' => sub {
	my $p = FakeLyrion::Client->new('t4');
	$FakeLyrion::prefs{t4} = { late => 0.330 };
	my ($ref, $s1, $s2) = joined($p);
	my $due = due($s1, $s2);
	FakeLyrion::stat($p, 'STMl');
	cmp_ok abs(startAt($p) - ($due - 0.330)), '<', 0.005, '330 ms earlier';
	cmp_ok startAt($p) - Time::HiRes::time(), '>', 0.1, 'still to come: it got that much more audio ahead';
};

subtest 'a buffer-ready too late for its start time: core starts it at once' => sub {
	my $p = FakeLyrion::Client->new('t5');
	my ($ref, $s1, $s2) = joined($p);
	report($ref, 2.0 + $s2->{startSec} - $s1->{startSec});    # the reference has reached its first byte meanwhile
	FakeLyrion::stat($p, 'STMl');
	is_deeply $p->{stat}, ['STMl'], 'core gets its buffer-ready';
	is startAt($p), undef, 'no start time';
	ok !$p->controller->{fadeIn}, 'no fade-in left for its next stream';
};

subtest 'a player that is first on the station starts as core starts it' => sub {
	my $p = FakeLyrion::Client->new('t6');
	push @held, FakeLyrion::tune('http://radio.test/timed' . ++$n, $p);
	ok !$p->controller->{fadeIn}, 'autostart on';
	FakeLyrion::stat($p, 'STMl');
	is_deeply $p->{stat}, ['STMl'], 'core gets its buffer-ready';
};

subtest 'a start time that got lost: core starts it, as on its buffer-ready' => sub {
	my $p = FakeLyrion::Client->new('t7');
	joined($p);
	FakeLyrion::stat($p, 'STMl');
	$p->{waiting} = 1;    # still not playing after its start time
	FakeLyrion::fire($p);
	is_deeply [grep { $_->[0] eq 'bufferReady' } @{ $p->{calls} }], [['bufferReady']], 'core starts it';

	my $q = FakeLyrion::Client->new('t8');
	joined($q);
	FakeLyrion::stat($q, 'STMl');
	FakeLyrion::fire($q);    # it plays
	is_deeply [grep { $_->[0] eq 'bufferReady' } @{ $q->{calls} }], [], 'one that started is left alone';
};

subtest 'other status messages reach core unchanged' => sub {
	my $p = FakeLyrion::Client->new('t9');
	joined($p);
	FakeLyrion::stat($p, $_) for qw(STMc STMt STMs);
	is_deeply $p->{stat}, [qw(STMc STMt STMs)], 'as they came';
};

subtest 'at shutdown core gets its status handling back' => sub {
	Plugins::AutoRadioSync::Plugin->shutdownPlugin;
	is $Slim::Networking::Slimproto::message_handlers{STAT}, $coreStat, 'core handler';
};

done_testing;

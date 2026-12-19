package Plugins::AutoRadioSync::Plugin;

# Players on the same station are fed from one relay (Station) and kept aligned
# with Lyrion's per-player primitives: no sync groups, nothing else shared.

use strict;
use base qw(Slim::Plugin::Base);

use Slim::Player::ProtocolHandlers;
use Slim::Player::Source;
use Slim::Player::Squeezebox2;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Timers;

use Plugins::AutoRadioSync::Align;
use Plugins::AutoRadioSync::HTTP;
use Plugins::AutoRadioSync::HTTPS;
use Plugins::AutoRadioSync::ProtocolHandler;
use Plugins::AutoRadioSync::Station;

use constant TICK       => 1.0;
use constant LEAD       => 0.3;    # guessed start-up time of a new player; the correction loop removes the rest
use constant FRESH      => 3.0;    # max age of a play point, as in Lyrion's checkSync
use constant SETTLE     => 2.0;    # wait after a correction before judging the player again
use constant AGREE_N    => 3;      # readings in a row ...
use constant AGREE      => 0.030;  # ... within this many seconds of each other
use constant LARGE      => 1.0;    # offsets above this (s) ...
use constant AGREE_LARGE => 15;    # ... need this many agreeing readings
use constant FAILED_FOR => 600;    # play a station that failed in the relay directly for this long
use constant MIN_OUTPUT => 44100 * 4 / 2;    # 0.5 s of 16-bit stereo in the player's output buffer

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.autoradiosync',
	defaultLevel => 'INFO',    # shortcut: INFO while spiking, back to WARN for release
	description  => 'PLUGIN_AUTORADIOSYNC',
});

my $prefs = preferences('server');

my %core;    # protocol => core handler we replaced

sub initPlugin {
	my $class = shift;
	$class->SUPER::initPlugin(@_);

	Slim::Player::ProtocolHandlers->registerHandler(arsync => 'Plugins::AutoRadioSync::ProtocolHandler');    # explicit, for tests
	for (qw(http https)) {
		$core{$_} = Slim::Player::ProtocolHandlers->handlerForProtocol($_);
		Slim::Player::ProtocolHandlers->registerHandler($_ => 'Plugins::AutoRadioSync::' . uc);
	}

	if (main::WEBUI) {
		require Plugins::AutoRadioSync::Settings;
		Plugins::AutoRadioSync::Settings->new;
	}

	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + TICK, \&_tick);
}

sub shutdownPlugin {
	Slim::Utils::Timers::killTimers(undef, \&_tick);
	Slim::Player::ProtocolHandlers->registerHandler($_ => $core{$_}) for keys %core;
}

my %failed;    # station url => time it could not be relayed

# a station that failed recently is played the normal way
sub failed { my $t = $failed{ $_[0] }; $t && Time::HiRes::time() - $t < FAILED_FOR }

# the relay lost the station: restart its players, directly unless $retry (radio must not stop because of the plugin)
sub fail {
	my ($station, $why, $retry) = @_;
	return if $station->{closed};    # a late callback of a station we closed ourselves
	$log->warn("$station->{url}: $why, " . ($retry ? 'reconnecting' : 'playing it directly'));
	$failed{ $station->{url} } = Time::HiRes::time() unless $retry;
	my @clients = map { $_->{client} } values %{ $station->{listeners} };
	$station->close;
	$_->execute(['playlist', 'jump', Slim::Player::Source::playingSongIndex($_)]) for @clients;
}

sub getDisplayName { 'PLUGIN_AUTORADIOSYNC' }

# station position (seconds) a listener is playing right now, or undef
sub position {
	my $stream = shift;
	return unless defined $stream->{start};

	my $client = $stream->{client};
	return unless $client->isPlaying;
	my $pp = Slim::Player::Squeezebox2::playPoint($client) or return;    # raw last STAT, also when unsynced
	my $now = Time::HiRes::time();
	return if $now - $pp->[0] > FRESH;
	return if $pp->[0] < $stream->{since};    # status from before this stream (e.g. the previous one after a rejoin)
	# running dry: it is about to stall, and squeezelite extrapolates elapsed through a stall
	return if ($client->outputBufferFullness || 0) < MIN_OUTPUT;

	# packetLatency is already in the play point (core's jiffiesToTimestamp); playDelay is the player's output delay
	my $apparentStart = $pp->[1] + ($prefs->client($client)->get('playDelay') || 0) / 1000;
	main::DEBUGLOG && $log->is_debug && $log->debug(sprintf("%s pp: age=%.3f elapsed=%.3f start=%.3f -> pos=%.3f",
		$client->name, $now - $pp->[0], $pp->[2], $stream->{start} / $stream->{station}{bps},
		Plugins::AutoRadioSync::Align::position($stream->{start}, $stream->{station}{bps}, $apparentStart, $now)));
	return Plugins::AutoRadioSync::Align::position($stream->{start}, $stream->{station}{bps}, $apparentStart, $now);
}

# oldest listener of $station with a known position, except $client
sub reference {
	my ($station, $client) = @_;
	for my $l (sort { $a->{since} <=> $b->{since} } values %{ $station->{listeners} }) {
		next if $client && $l->{client} == $client;
		my $pos = position($l);
		return ($l, $pos) if defined $pos;
	}
	return;
}

# where a new listener starts: just ahead of the others, or at the live edge
sub startByte {
	my ($station, $client) = @_;
	my (undef, $pos) = reference($station, $client);

	# nobody to follow: start bufferSecs + 1 s behind live, so short station stalls don't run it dry
	if (!defined $pos) {
		my $byte = $station->{total} - (($prefs->get('bufferSecs') || 3) + 1) * $station->{bps};
		return $byte > $station->{base} ? $byte : $station->{base};
	}

	# like a sync group's start: a player with a known start delay is sent off that much earlier
	my $lead = LEAD + ($prefs->client($client)->get('startDelay') || 0) / 1000;
	my $byte = int(($pos + $lead) * $station->{bps});
	$byte = $station->{base}  if $byte < $station->{base};
	$byte = $station->{total} if $byte > $station->{total};
	main::INFOLOG && $log->info(sprintf("%s joins %s at %.3f s", $client->name, $station->{url}, $pos + $lead));
	return $byte;
}

sub _tick {
	my $now = Time::HiRes::time();
	Slim::Utils::Timers::setTimer(undef, $now + TICK, \&_tick);

	for my $station (Plugins::AutoRadioSync::Station->all) {
		my @listeners = values %{ $station->{listeners} };
		next unless @listeners > 1;

		$_->{client}->requestStatus for @listeners;    # fresh play points for the next tick

		my ($ref, $refPos) = reference($station) or next;
		for my $l (@listeners) {
			next if $l == $ref || ($l->{settle} || 0) > $now;
			my $client = $l->{client};
			next unless $prefs->client($client)->get('maintainSync');

			my $pos = position($l);
			next unless defined $pos;

			# act only on AGREE_N readings in a row that agree: single play points can be off by seconds
			my $seen = $l->{deltas} ||= [];
			push @$seen, $pos - $refPos;
			shift @$seen while @$seen > AGREE_LARGE;
			my $agree = sub { my @d = sort { $a <=> $b } @$seen[ -$_[0] .. -1 ]; $d[-1] - $d[0] <= AGREE ? $d[ $_[0] / 2 ] : undef };
			next unless @$seen >= AGREE_N;
			my $delta = $agree->(AGREE_N);
			next unless defined $delta;
			# wrong play points come in bursts of seconds; a real stall stays, so large steps wait longer
			next if abs($delta) > LARGE && !(@$seen == AGREE_LARGE && defined $agree->(AGREE_LARGE));

			my $act = Plugins::AutoRadioSync::Align::correction($delta, ($prefs->client($client)->get('minSyncAdjust') || 0) / 1000) or next;
			my ($what, $secs) = @$act;

			@$seen = ();
			main::INFOLOG && $log->info(sprintf("%s is %+.0f ms vs %s: %s", $client->name, $delta * 1000, $ref->{client}->name, $what));

			if ($what eq 'pause') {
				$client->pauseForInterval($secs);
				$l->{settle} = $now + $secs + SETTLE;
			}
			elsif ($what eq 'skip') {
				$client->skipAhead($secs);
				$l->{settle} = $now + SETTLE;
			}
			else {
				# too far off to skip or pause (e.g. back from a long pause): reopen its stream, which starts at the others' position
				$client->execute(['playlist', 'jump', Slim::Player::Source::playingSongIndex($client)]);
				$l->{settle} = $now + SETTLE;
			}
		}
	}
}

1;

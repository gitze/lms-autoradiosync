package Plugins::AutoRadioSync::Plugin;

# Players on the same station are fed from one relay (Station) and kept aligned
# with Lyrion's per-player primitives: no sync groups, nothing else shared.

use strict;
use base qw(Slim::Plugin::Base);

use Slim::Control::Request;
use Slim::Networking::Slimproto;
use Slim::Player::ProtocolHandlers;
use Slim::Player::Source;
use Slim::Player::Squeezebox2;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Timers;

use Scalar::Util ();

use Plugins::AutoRadioSync::Align;
use Plugins::AutoRadioSync::HTTP;
use Plugins::AutoRadioSync::HTTPS;
use Plugins::AutoRadioSync::ProtocolHandler;
use Plugins::AutoRadioSync::Station;

use constant TICK       => 1.0;
use constant LEAD       => 0.3;    # audio a joiner gets ahead of its reference for the time until its buffer is ready (spike: 0.05-0.1 s)
use constant AIRPLAY_READ_AHEAD => 1.0;    # squeeze2raop's default read_ahead (s), the same for a bridge
use constant LEARN      => 0.5;    # a join moves how late a player learnt it starts this far towards what it showed (#41)
use constant MAX_MISS   => 3.0;    # a join that missed by more did not start late, it failed (DENON switched on: 2.5 s)
use constant BRIDGE_NEEDS => 1.5;  # audio (s) squeeze2raop holds before it plays, beyond the buffer threshold: 4.3-4.6 s in all (spike)
use constant JOIN_ROOM  => 2.5;    # a bridge joins 1.3 s ahead of the first listener and needs bufferSecs + BRIDGE_NEEDS from there
use constant IDLE       => 30;     # a player that played less long ago starts warm: squeeze2raop keeps the speaker's AirPlay session this long
use constant FRESH      => 3.0;    # max age of a play point, as in Lyrion's checkSync
use constant SETTLE     => 2.0;    # wait after a correction before judging the player again
use constant JOIN_N     => 2;      # a joiner: act on its first this many readings if they agree within AGREE
use constant AVG_N      => 8;      # small offsets: average this many readings ...
use constant SIGNIFICANT => 3;     # ... and act only if the mean is this many standard errors from 0
use constant AGREE      => 0.030;  # large offsets: readings must lie within this many seconds of each other
use constant LARGE      => 1.0;    # offsets above this (s) ...
use constant AGREE_LARGE => 4;     # ... need this many readings in a row that agree (#53)
use constant FAILED_FOR => 600;    # play a station that failed in the relay directly for this long
use constant STARTS_WITHIN => 5;   # a player restart() sent to a new stream has part of it by then
use constant MIN_OUTPUT => 44100 * 4 / 2;    # bytes in the player's output buffer: 0.25 s (8 bytes a frame, see OUTPUT_RATE)
use constant OUTPUT_RATE => 48000 * 8;      # output buffer bytes a second: 8 a frame (squeezelite, SqueezePlay); 48 kHz errs on the safe side
use constant KEEP       => 0.5;    # audio (s) a skip leaves in the player's output buffer
use constant TIMED_MIN  => 0.05;   # a joiner ready this close to its start time (or later) is started at once (#51)
use constant TIMED_WAIT => 2.0;    # a joiner not playing this long after its start time: core starts it (#51)

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.autoradiosync',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_AUTORADIOSYNC',
});

my $prefs = preferences('server');
my $own   = preferences('plugin.autoradiosync');

my %core;    # protocol => core handler we replaced
my $coreStat;    # core's handler of a player's status messages (STAT)
our %timed;      # client id => its stream, buffering for its start time (#51)

sub initPlugin {
	my $class = shift;
	$class->SUPER::initPlugin(@_);

	for (qw(http https)) {
		$core{$_} = Slim::Player::ProtocolHandlers->handlerForProtocol($_);
		Slim::Player::ProtocolHandlers->registerHandler($_ => 'Plugins::AutoRadioSync::' . uc);
	}

	if (main::WEBUI) {
		require Plugins::AutoRadioSync::Settings;
		Plugins::AutoRadioSync::Settings->new;
		require Plugins::AutoRadioSync::PlayerSettings;
		Plugins::AutoRadioSync::PlayerSettings->new;
	}

	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + TICK, \&_tick);
	Slim::Control::Request::subscribe(\&_onResume, [['playlist'], ['pause']]);
	Slim::Control::Request::subscribe(\&_onSync, [['playlist'], ['sync']]);
	Slim::Control::Request::subscribe(\&_onPower, [['power']]);
	$coreStat = $Slim::Networking::Slimproto::message_handlers{STAT};
	Slim::Networking::Slimproto::addHandler(STAT => \&_stat) if $coreStat;
}

# after every plugin's initPlugin: stations of plugins with their own scheme on core's HTTP(S) handler
sub postinitPlugin {
	for my $proto (Slim::Player::ProtocolHandlers->registeredHandlers) {
		my $h = Slim::Player::ProtocolHandlers->handlerForProtocol($proto);
		next unless $h && $h =~ /::/ && $h !~ /^(?:Slim|Plugins::AutoRadioSync)::/;
		Slim::Player::ProtocolHandlers->loadHandler($proto);    # core loads handlers on first use
		my $w = Plugins::AutoRadioSync::HTTP::wrap($h)
			or $log->info("not relaying live stations of $proto:// ($h): its plugin handles the stream itself"), next;
		$log->info("relaying live stations of $proto:// ($h)");
		$core{$proto} = $h;
		Slim::Player::ProtocolHandlers->registerHandler($proto => $w);
	}
}

sub shutdownPlugin {
	Slim::Utils::Timers::killTimers(undef, \&_tick);
	Slim::Control::Request::unsubscribe($_) for \&_onResume, \&_onSync, \&_onPower;
	Slim::Networking::Slimproto::addHandler(STAT => $coreStat) if $coreStat;
	Slim::Player::ProtocolHandlers->registerHandler($_ => $core{$_}) for keys %core;
}

my %failed;    # station url => time it could not be relayed

# a station that failed recently is played the normal way
sub failed { my $t = $failed{ $_[0] }; $t && Time::HiRes::time() - $t < FAILED_FOR }

# the relay lost the station (radio must not stop because of the plugin). $retry: its streams
# just end, and core retries them like any radio stream that drops (StreamingController::_RetryOrNext,
# _willRetry), which opens the station again. Otherwise its players restart and play it directly.
sub fail {
	my ($station, $why, $retry) = @_;
	return if $station->{closed};    # a late callback of a station we closed ourselves
	$log->warn("$station->{url}: $why, " . ($retry ? 'core retries it' : 'playing it directly'));
	my @clients = map { $_->{client} } values %{ $station->{listeners} };
	$station->close;    # its streams end (ProtocolHandler::sysread)
	return Plugins::AutoRadioSync::HTTP::dropped($station->{url}, @clients) if $retry;
	$failed{ $station->{url} } = Time::HiRes::time();
	restart($_) for @clients;
}

# reopen a player's stream. An entry of several streams (TuneIn: an ad, then the station) restarts the same Song
# ('+0': core's restart); a jump to its index rescans it, and TuneIn's ad comes back under a new URL each time (#35, #40)
sub restart {
	my ($client, $again) = @_;
	my $song = $client->streamingSong;
	$client->execute(['playlist', 'jump', $song && $song->isPlaylist ? '+0' : Slim::Player::Source::playingSongIndex($client)]);
	return if $again;
	Slim::Utils::Timers::killTimers($client, \&_started);
	Slim::Utils::Timers::setTimer($client, Time::HiRes::time() + STARTS_WITHIN, \&_started);
}

# The player can have the old stream's response headers on their way when the restart sends it to a direct stream
# (TuneIn's ad). Core takes them for the new stream's and sends its go-ahead (cont) early; squeezelite then ignores
# the real one and waits forever, silent (#44). Core cannot tell whose headers they are: restart it once more.
sub _started {
	my $client = shift;
	return if !$client->isPlaying || $client->isPlaying('really') || $client->bufferFullness;
	$log->warn($client->name . ' has not started ' . STARTS_WITHIN . ' s after a restart: restarting it once more');
	restart($client, 1);
}

sub getDisplayName { 'PLUGIN_AUTORADIOSYNC' }

# station position (seconds) a listener is playing right now, or undef
sub position {
	my $stream = shift;
	return unless defined $stream->{startSec};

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
	my $pos = Plugins::AutoRadioSync::Align::position($stream->{startSec}, $apparentStart, $now);
	main::DEBUGLOG && $log->is_debug && $log->debug(sprintf("%s pp: age=%.3f elapsed=%.3f start=%.3f -> pos=%.3f",
		$client->name, $now - $pp->[0], $pp->[2], $stream->{startSec}, $pos));
	return $pos;
}

# oldest listener of $station with a known position, except $client
# a bridge's play point is less exact than a native player's (docs/adr/0001)
sub bridge { ($_[0]->{client}->modelName || '') =~ /bridge/i ? 1 : 0 }

sub reference {
	my ($station, $client) = @_;
	# the oldest listener, but a native player before any bridge
	for my $l (sort { bridge($a) <=> bridge($b) || $a->{since} <=> $b->{since} } values %{ $station->{listeners} }) {
		next if $client && $l->{client} == $client;
		my $pos = position($l);
		# one playing behind the ring buffer cannot be joined: it is the one to rejoin the others
		return ($l, $pos) if defined $pos && $pos >= ($station->{ft}[0] // 0);
	}
	return;
}

# $station's listeners hear, or may hear, an ad: who joins them now would hear it too
sub inAd {
	my $station = shift;
	return 1 if $station->ad;
	return 0 unless $station->{adEnd};
	my (undef, $pos) = reference($station);
	return !defined $pos || $pos < $station->{adEnd};
}

# where a new listener starts: just ahead of the others, or at the live edge; and the station time it joins
# the others at, if it has any to follow, and how far ahead that is, if it has the audio to start in time
sub startByte {
	my ($station, $client, $cold) = @_;
	my (undef, $pos) = reference($station, $client);

	# nobody to follow: start bufferSecs + 1 s behind live, so short station stalls don't run it dry, and JOIN_ROOM more
	if (!defined $pos) {
		my $behind = ($prefs->get('bufferSecs') || 3) + 1 + JOIN_ROOM;
		return $station->byteAt($station->liveTime - $behind) // $station->{base};
	}

	# it is started at the moment its reference plays its first byte (#51), and needs the audio up to its buffer-ready.
	# Like a sync group's start, a player with a known start delay is started that much earlier; an AirPlay bridge
	# without one plays its read-ahead later than it receives (docs/adr/0001). And what its earlier joins showed it
	# plays late (learn): its output buffer, which squeezelite does not count at its start time; a bridge that was
	# idle first sets up its speaker's AirPlay session, 0.4-2.5 s (docs/adr/0001), learnt apart
	my $delay = ($prefs->client($client)->get('startDelay') || 0) / 1000;
	$delay ||= AIRPLAY_READ_AHEAD if ($client->modelName || '') eq 'RaopBridge';
	my $late = $own->client($client)->get(latePref($cold)) || 0;
	my $lead = LEAD + $delay + $late;
	# a player starts once it holds its buffer threshold (core: bufferSecs of audio), the spike's AirPlay bridge 1.5 s
	# more. With less ahead of it, it waits for the live edge and lands where that puts it, whatever its lead (#41)
	my $need = ($prefs->get('bufferSecs') || 3) + (($client->modelName || '') eq 'RaopBridge' ? BRIDGE_NEEDS : 0);
	my $onTime = $station->liveTime - ($pos + $lead) >= $need;
	return ($station->byteAt($pos + $lead) // $station->{total}, $pos + $lead, $onTime ? $lead : undef, $late);
}

# the loop's first offset of a player after it joined, started $late s early: it plays that much more or less late (#41)
sub learn {
	my ($client, $late, $delta, $cold) = @_;
	my $p   = $own->client($client);
	my $was = $p->get(latePref($cold));
	my $now = $late - $delta;
	$now = $was + LEARN * ($now - $was) if defined $was;
	$p->set(latePref($cold), $now);
	main::INFOLOG && $log->info(sprintf("%s started %+.0f ms off (%s): plays %.0f ms late", $client->name, $delta * 1000, $cold ? 'cold' : 'warm', $now * 1000));
}

sub latePref { $_[0] ? 'lateCold' : 'late' }

# play after pause (core notifies 'playlist pause 0'): radio, no timeshift, so rejoin the others at once like a new listener;
# a player paused while alone on the station, now others play it from the relay, joins them (#50)
sub _onResume {
	my $request = shift;
	return if $request->getParam('_newvalue');
	my $client = $request->client or return;
	return if ungrouped($client);
	for my $station (Plugins::AutoRadioSync::Station->all) {
		my $l = $station->{listeners};
		next unless grep { $_ ne $client->id } keys %$l;
		next unless $l->{ $client->id } || Plugins::AutoRadioSync::HTTP::solo($station->{url}, $client) && !inAd($station);    # else _tick gathers it
		main::INFOLOG && $log->info($client->name . " resumes: rejoining $station->{url}");
		restart($client);
	}
}

# The last player of a sync group plays on with the stream core opened for the group, which the relay left to core.
# Now it is a player like any other: it joins those on the station, or is alone there until one comes (#65)
sub ungrouped {
	my $client = shift;
	my $song = $client->isPlaying && $client->streamingSong or return;
	return if ($song->currentTrackHandler || '') !~ /AutoRadioSync/;    # its plugin handles the stream itself
	return if grep { $_->{listeners}{ $client->id } } Plugins::AutoRadioSync::Station->all;
	return unless Plugins::AutoRadioSync::HTTP::relays($client, $song);
	main::INFOLOG && $log->info($client->name . ' is left over from a sync group: joining the others on ' . $song->streamUrl);
	restart($client);
	return 1;
}

# core notifies it for the group's (new) master after each change of its players, and for the one that left, which it stopped
sub _onSync {
	my $client = $_[0]->client or return;
	my @on = $client->controller->activePlayers;
	ungrouped($on[0]) if @on == 1;
}

# a player switched off stays in its group, but core stops it and plays on with the others
sub _onPower { my $client = $_[0]->client; _onSync(@_) if $client && !$client->power }

# A joiner buffers with autostart off (ProtocolHandler::new). Core would start it as soon as its buffer is ready (STMl);
# it starts when its reference plays its first byte instead, as core starts the players of a sync group (#51)
sub _stat {
	my ($client, $data) = @_;
	my $stream = substr($$data, 0, 4) eq 'STMl' && delete $timed{ $client->id };
	return $coreStat->($client, $data) unless $stream;
	delete $client->controller->{fadeIn};    # it was there only to get autostart off
	my $at = startAt($stream);
	return $coreStat->($client, $data) unless $at;    # core starts it at once; the loop does the rest
	# to core a heartbeat: it waits for the player to report its start (STMs), as for one with autostart
	substr($$data, 0, 4) = 'STMt';
	$coreStat->($client, $data);
	$client->bufferReady(1);
	$client->startAt($at);
	Slim::Utils::Timers::setTimer($client, $at + TIMED_WAIT, \&_timedLost, $stream);
}

# when a joiner must start to play its first byte as its reference does, or undef if that is too soon
sub startAt {
	my $stream = shift;
	my $client = $stream->{client};
	return unless defined $stream->{startSec};
	my (undef, $refPos) = reference($stream->{station}, $client) or return;
	my $cp = $prefs->client($client);
	my $early = (($cp->get('startDelay') || 0) + ($cp->get('playDelay') || 0)) / 1000 + ($stream->{late} || 0);
	my $in = $stream->{startSec} - $refPos - $early;
	main::INFOLOG && $log->info(sprintf("%s is ready: starts in %.0f ms", $client->name, $in * 1000));
	return $in >= TIMED_MIN ? Time::HiRes::time() + $in : undef;
}

# its start time got lost: core starts it now, as on its buffer-ready
sub _timedLost {
	my ($client, $stream) = @_;
	return if $client->isPlaying(1) || !$client->isPlaying || ($stream->{station}{listeners}{ $client->id } || 0) != $stream;
	$log->warn($client->name . ' has not started at its start time: starting it now');
	$client->controller->playerBufferReady($client);
}

# the other players read $delta too (their last AGREE_LARGE readings' median is closer to it than to 0): the reference moved.
# None to ask (two players): it cannot tell, and the one ahead follows the reference as before
sub agreed {
	my ($delta, @others) = @_;
	my @votes = grep { @{ $_->{deltas} } >= AGREE_LARGE } @others or return;
	for (@votes) {
		my @d = sort { $a <=> $b } @{ $_->{deltas} }[ -AGREE_LARGE() .. -1 ];
		return if abs(($d[ $#d / 2 ] + $d[ @d / 2 ]) / 2 - $delta) > $delta / 2;
	}
	return 1;
}

sub _tick {
	my $now = Time::HiRes::time();
	Slim::Utils::Timers::setTimer(undef, $now + TICK, \&_tick);

	for my $station (Plugins::AutoRadioSync::Station->all) {
		# a sync group took the player from the relay: core stops it but leaves its old stream open (StreamingController::sync
		# drops the controller that holds it). A paused group rejoins the others when it plays again (_onResume)
		$_->close for grep { $_->{client}->isSynced(1) && !$_->{client}->isPaused } values %{ $station->{listeners} };
		my @listeners = values %{ $station->{listeners} };
		Plugins::AutoRadioSync::HTTP::gather($station) if @listeners;
		next unless @listeners > 1;

		$_->{client}->requestStatus for @listeners;    # fresh play points for the next tick

		my ($ref, $refPos) = reference($station) or next;
		Scalar::Util::weaken($station->{ref} = $ref);    # shown on the admin page; not a reason to keep a stream (#28)
		# every player's reading first: each decision below can then ask the others' of this tick (#57)
		my @read;
		for my $l (@listeners) {
			next if $l == $ref || ($l->{settle} || 0) > $now || !$prefs->client($l->{client})->get('maintainSync');
			my $pos = position($l);
			next unless defined $pos;
			# play points are noisy (+-20 ms on TECHO5) and can be off by seconds now and then
			my $seen = $l->{deltas} ||= [];
			push @$seen, $pos - $refPos;
			shift @$seen while @$seen > AVG_N;
			push @read, $l;
		}

		# native players first: one ahead of a stalled reference moves the reference, before a bridge follows it (a bridge never does)
		for my $l (sort { bridge($a) <=> bridge($b) } @read) {
			my $client = $l->{client};
			my $seen = $l->{deltas};

			# a joiner's readings are its start-up miss and agree from the first or second one on (the first can be
			# off by 0.3 s): act on the first JOIN_N that agree, not 8-15 s later with the next players joining (home: 5 s apart)
			my @j = sort { $a <=> $b } @$seen[ -(@$seen < JOIN_N ? @$seen : JOIN_N) .. -1 ];
			my $mid = ($j[ $#j / 2 ] + $j[ @j / 2 ]) / 2;    # their median
			my $join = exists $l->{lead} && @$seen >= JOIN_N && @$seen < AVG_N && $j[-1] - $j[0] <= AGREE && abs($mid) <= MAX_MISS;
			# a stall: readings agree on the new offset from the first one after it on; squeezelite's elapsed runs on
			# through a stall and jumps back (#33), one wrong reading that the agreement leaves out
			my @d = @$seen < AGREE_LARGE ? () : sort { $a <=> $b } @$seen[ -AGREE_LARGE() .. -1 ];
			my $dmid = @d && ($d[ $#d / 2 ] + $d[ @d / 2 ]) / 2;
			my $large = !$join && @d && $d[-1] - $d[0] <= AGREE && abs($dmid) > LARGE;
			next unless $join || $large || @$seen >= AVG_N;
			my ($delta, $mean, $var) = ($mid, $mid, 0);    # a joiner: trusted as its readings agree
			($delta, $mean) = ($dmid) x 2 if $large;
			unless ($join || $large) {
				my @w = @$seen[ -AVG_N() .. -1 ];
				$mean = 0; $mean += $_ / AVG_N for @w;
				$var = 0;  $var += ($_ - $mean)**2 / (AVG_N - 1) for @w;
				my @s = sort { $a <=> $b } @w;
				$delta = ($s[ AVG_N / 2 - 1 ] + $s[ AVG_N / 2 ]) / 2;    # median: after a step (a stall) the new level, where the mean takes only part of it
			}
			$l->{offset} = $delta;    # shown on the admin page
			next if !$join && !$large && abs($mean) > LARGE;    # a step over a second whose readings do not agree (yet)
			# the first offset after a join is how far its start-up missed; seconds more are a failed start, no start-up
			my $lead = delete $l->{lead};
			learn($client, $l->{late}, $delta, $l->{cold}) if defined $lead && abs($delta) <= MAX_MISS;
			if (abs($mean) <= LARGE) {
				next if abs($mean) < SIGNIFICANT * sqrt($var / AVG_N);    # not distinguishable from noise; the threshold is the player's minSyncAdjust (#63)
			}

			# far ahead of the reference: the reference stalled. It catches up; the others following it back would drift
			# behind live with every stall until the reference falls out of the station buffer (seen in the spike, #7)
			my ($who, $other) = ($l, $ref);
			# under a second it may as well run ahead itself: the reference moves only if all the others read the same (#57)
			if (!$join && $delta > 0 && ($delta > LARGE || agreed($delta, grep { $_ != $l } @read))
				&& bridge($l) <= bridge($ref) && $prefs->client($ref->{client})->get('maintainSync')) {    # a bridge never moves a native player
				($who, $other, $delta) = ($ref, $l, -$delta);
				$client = $ref->{client};
			}

			my $act = Plugins::AutoRadioSync::Align::correction($delta, ($prefs->client($client)->get('minSyncAdjust') || 0) / 1000) or next;
			my ($what, $secs) = @$act;
			if ($what eq 'skip') {
				# squeezelite drops a skip from its output buffer at once and forgets what is not there yet: a larger
				# skip empties it, an audible gap (#37). Skip what it holds; the rest on a later tick
				my $rate = OUTPUT_RATE / (($client->modelName || '') eq 'RaopBridge' ? 2 : 1);    # squeeze2raop: 4 bytes a frame
				my $max  = ($client->outputBufferFullness || 0) / $rate - KEEP;
				if ($max < KEEP && $secs > LARGE) {
					$what = 'restart';    # a small buffer would take many rounds or never get there: one short gap instead
				}
				else {
					next if $max < Plugins::AutoRadioSync::Align::MIN_ADJUST;
					$secs = $max if $secs > $max;
				}
			}

			@$seen = ();
			$who->{corrections}++;
			delete $l->{offset};    # measure afresh
			main::INFOLOG && $log->info(sprintf("%s is %+.0f ms vs %s: %s", $client->name, $delta * 1000, $other->{client}->name, $what));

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
				restart($client);
				$l->{settle} = $now + SETTLE;
			}

			if ($who == $ref) {    # every reading against the old reference position is void now
				$_->{deltas} = [], $_->{settle} = $now + SETTLE, delete $_->{offset} for @listeners;
				last;
			}
		}
	}
}

1;

package Plugins::AutoRadioSync::ProtocolHandler;

# Serves a station to one player from the shared ring buffer.

use strict;

use Errno qw(EINTR);
use Scalar::Util qw(weaken);
use Symbol ();

# core treats the stream handler like a socket (Select reads ${*$fh}{...}), so the object is a glob;
# its hash slot holds our fields and stays readable as $self->{...}
use overload '%{}' => sub { \%{ *{ $_[0] } } }, fallback => 1;

use Plugins::AutoRadioSync::Align;
use Plugins::AutoRadioSync::Station;

# load balancers redirect each player to another server: the station is the URL before the redirect;
# a plugin's own URL (sverigesradio://live/132) is the station, whatever it resolves to for this player
sub stationUrl { stationKey(sourceUrl(@_)) }

# where the station is fetched from
sub sourceUrl {
	my ($song, $url) = @_;
	my $track = $song && $song->currentTrack;
	my $own = $track && $track->url;
	return $own if $own && $own !~ m{^https?://}i;
	return ($track && $track->can('redir') && $track->redir) || $url;
}

# without AdsWizz's per-listener parameters: Planet Radio puts the time of each play in them (#58)
sub stationKey {
	my $url = shift;
	my ($base, $query) = split /\?/, $url, 2;
	return $url unless defined $query && $base =~ m{^https?://}i;
	my $kept = join '&', grep { !/^(?:aw_0_|amsparams=)/ } split /&/, $query;
	return length $kept ? "$base?$kept" : $base;
}

# what a decoder plays at elapsed 0, in seconds after the start of the first frame, whose duration is $frame. Counted nowhere:
# MP3: SqueezePlay drops the first frame, it looks for a Xing header in it (decode_mad.c, #66). squeezelite only with a LAME header
# AAC: faad2 (squeezelite, and the server where it converts) gives nothing for the first frame. fdk-aac (SqueezePlay) gives it,
# but its limiter holds the sound back by 15 ms (#67)
my %squeezePlay = map { $_ => 1 } qw(baby fab4 squeezeplay);

sub decoderSkips {
	my ($model, $mp3, $frame) = @_;
	return $squeezePlay{$model} ? $frame : 0 if $mp3;
	return $squeezePlay{$model} ? -0.015 : $frame;
}

our %lastRead;    # client id => when it last read a relay stream: it has played since

sub new {
	my ($class, $args) = @_;
	my $client  = $args->{client};
	my $src     = sourceUrl($args->{song}, $args->{url});
	my $url     = stationKey($src);
	my $station = Plugins::AutoRadioSync::Station->get($url, $url =~ m{^https?://}i ? $src : $args->{song}->streamUrl);

	my $self = bless Symbol::gensym(), $class;
	my $cold = Time::HiRes::time() - ($lastRead{ $client->id } || 0) > Plugins::AutoRadioSync::Plugin::IDLE();
	my ($pos, $joins, $lead, $late) = Plugins::AutoRadioSync::Plugin::startByte($station, $client, $cold);
	%$self = (
		station => $station,
		client  => $client,
		pos     => $pos,
		joins   => $joins,    # logged on the first read: C-3PO's probe opens a stream and closes it unread (#29)
		lead    => $lead,     # set while it joins: the loop learns from its first offset (#41)
		late    => $late,     # how much earlier it is started for what it learnt it plays late
		cold    => $cold,
		since   => Time::HiRes::time(),
		format  => Plugins::AutoRadioSync::HTTP::streamFormat($args->{song}),    # mp3 or aac: HTTP::whyNot relays no other
	);

	main::DEBUGLOG && Slim::Utils::Log::logger('plugin.autoradiosync')->debug(sprintf("%s new stream: pos=%d base=%d total=%d", $client->name, $self->{pos}, $station->{base}, $station->{total}));

	# replace an earlier stream of the same player, but keep it: if this one closes first, core still plays that one
	# (C-3PO opens and closes a second stream on every newsong, #27)
	push @{ $station->{streams}{ $client->id } }, $self;

	# a joiner buffers with autostart off and is started at a set time (Plugin::_stat, #51). Core streams with autostart
	# off for a sync group or a fade-in (StreamingController::_Stream), which it reads after this; under a second
	# there is no fade (Squeezebox::stream_s sends whole seconds)
	if (defined $lead && $client->can('startAt')) {
		weaken($Plugins::AutoRadioSync::Plugin::timed{ $client->id } = $self);
		$client->controller->{fadeIn} ||= 0.001;
	}
	_listen($station, $client->id, $self);

	# core retries a live stream that drops; it learns "live" only from headers it reads itself
	$args->{song}->isLive(1) if $args->{song};

	# the title already playing; later ones arrive with the station's metadata
	# core's parsers can die (RadioArtwork on a plugin's URL): the title is not worth the stream
	eval { Slim::Player::Protocols::HTTP->parseMetadata($client, undef, "StreamTitle='$station->{nowPlaying}';") } if $station->{nowPlaying};
	return $self;
}

sub sysread {
	my $self = $_[0];
	my $len  = $_[2];
	my $s    = $self->{station};

	return 0 if $s->{closed};    # the station dropped: end of stream
	$lastRead{ $self->{client}->id } = Time::HiRes::time();
	$self->{pos} = $s->{base} if $self->{pos} < $s->{base};    # fell out of the buffer

	if (!defined $self->{start}) {
		# the first byte a player gets must start a frame (MP3 or ADTS)
		my $i = Plugins::AutoRadioSync::Align::frameStart(\$s->{buf}, $self->{pos} - $s->{base});
		if (!defined $i) {
			# 64 KB without two frames in a row: not MP3/ADTS after all
			Plugins::AutoRadioSync::Plugin::fail($s, 'no MP3/AAC frames') if $s->{total} - $self->{pos} > 65536;
			$! = EINTR;
			return undef;
		}
		my $start = $s->{base} + $i;
		# the first frames lack their MP3 bit reservoir: one decoder drops them, another plays them padded (#62).
		# It gets them blanked, silence for any decoder, and its elapsed counts from the first frame
		my $lost = Plugins::AutoRadioSync::Align::lostFrames(\$s->{buf}, $i);
		if (!defined $lost) { $! = EINTR; return undef }    # the frames after it are not here yet
		my $sec = $s->timeAt($start);
		if (!defined $sec) { $! = EINTR; return undef }    # not indexed yet
		my $mp3 = (ord(substr($s->{buf}, $i + 1, 1)) & 0xFE) == 0xFA;    # not ADTS
		$sec += decoderSkips($self->{client}->model || '', $mp3, Plugins::AutoRadioSync::Align::frameDuration(\$s->{buf}, $i));
		$self->{pos} = $self->{start} = $start;
		$self->{startSec} = $sec;
		$self->{head} = Plugins::AutoRadioSync::Align::blank(\$s->{buf}, $i, $lost);
		main::DEBUGLOG && Slim::Utils::Log::logger('plugin.autoradiosync')->debug(sprintf("%s first frame at %d, plays from %.3f s (%d frames blanked)", $self->{client}->name, $start, $sec, $lost));
		main::INFOLOG && defined $self->{joins} && Slim::Utils::Log::logger('plugin.autoradiosync')->info(sprintf("%s joins %s at %.3f s", $self->{client}->name, $s->{url}, $self->{joins}));
	}

	my $avail = $s->{total} - $self->{pos};
	if ($avail <= 0) { $! = EINTR; return undef }

	$len = $avail if $len > $avail;
	$_[1] = substr($s->{buf}, $self->{pos} - $s->{base}, $len);
	my $off = $self->{pos} - $self->{start};
	if ($off < length $self->{head}) {    # still in the blanked frames
		my $n = length($self->{head}) - $off;
		$n = $len if $n > $len;
		substr($_[1], 0, $n) = substr($self->{head}, $off, $n);
	}
	$self->{pos} += $len;
	return $len;
}

sub close {
	my $self = shift;
	my $s    = $self->{station};
	my $id   = $self->{client}->id;
	my $open = $s->{streams}{$id} || [];
	@$open = grep { $_ && $_ != $self } @$open;
	weaken($_) for @$open;
	return unless ($s->{listeners}{$id} || 0) == $self;
	return _listen($s, $id, $open->[-1]) if @$open;
	delete $s->{streams}{$id};
	$s->release($id);
}

# the station holds streams weakly: core can drop one without close (Song::open when the transcoder command fails, #28);
# then it closes itself, as core's SongStreamController does
sub _listen { my ($s, $id, $stream) = @_; weaken($s->{listeners}{$id} = $stream); weaken($_) for @{ $s->{streams}{$id} } }

sub DESTROY { local $@; eval { $_[0]->close } }

sub opened        { 0 }
sub contentType   { $_[0]->{format} }
sub bitrate       { $_[0]->{station}->kbps * 1000 }

1;

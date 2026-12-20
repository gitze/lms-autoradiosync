package Plugins::AutoRadioSync::ProtocolHandler;

# Serves a station to one player from the shared ring buffer.

use strict;

use Errno qw(EINTR);
use Symbol ();

# core treats the stream handler like a socket (Select reads ${*$fh}{...}), so the object is a glob;
# its hash slot holds our fields and stays readable as $self->{...}
use overload '%{}' => sub { \%{ *{ $_[0] } } }, fallback => 1;

use Plugins::AutoRadioSync::Align;
use Plugins::AutoRadioSync::Station;

# load balancers redirect each player to another server: the station is the URL before the redirect;
# a plugin's own URL (sverigesradio://live/132) is the station, whatever it resolves to for this player
sub stationUrl {
	my ($song, $url) = @_;
	my $track = $song && $song->currentTrack;
	my $own = $track && $track->url;
	return $own if $own && $own !~ m{^https?://}i;
	return ($track && $track->can('redir') && $track->redir) || $url;
}

sub new {
	my ($class, $args) = @_;
	my $client  = $args->{client};
	my $url     = stationUrl($args->{song}, $args->{url});
	my $station = Plugins::AutoRadioSync::Station->get($url, $url =~ m{^https?://}i ? $url : $args->{song}->streamUrl);

	my $self = bless Symbol::gensym(), $class;
	%$self = (
		station => $station,
		client  => $client,
		pos     => Plugins::AutoRadioSync::Plugin::startByte($station, $client),
		since   => Time::HiRes::time(),
	);

	main::DEBUGLOG && Slim::Utils::Log::logger('plugin.autoradiosync')->debug(sprintf("%s new stream: pos=%d base=%d total=%d", $client->name, $self->{pos}, $station->{base}, $station->{total}));

	# replace an earlier stream of the same player, but keep it: if this one closes first, core still plays that one
	# (C-3PO opens and closes a second stream on every newsong, #27)
	push @{ $station->{streams}{ $client->id } }, $self;
	$station->{listeners}{ $client->id } = $self;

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
		# its elapsed counts from the first frame its decoder can play: frames before it are lost unseen (MP3 bit reservoir)
		my $lost = Plugins::AutoRadioSync::Align::lostFrames(\$s->{buf}, $i);
		if (!defined $lost) { $! = EINTR; return undef }    # the frames after it are not here yet
		my $played = $start;
		$played += Plugins::AutoRadioSync::Align::frameLength(\$s->{buf}, $played - $s->{base}) for 1 .. $lost;
		my $sec = $s->timeAt($played);
		if (!defined $sec) { $! = EINTR; return undef }    # not indexed yet
		$self->{pos} = $self->{start} = $start;
		$self->{startSec} = $sec;
		main::DEBUGLOG && Slim::Utils::Log::logger('plugin.autoradiosync')->debug(sprintf("%s first frame at %d, plays from %.3f s (%d frames lost)", $self->{client}->name, $start, $sec, $lost));
	}

	my $avail = $s->{total} - $self->{pos};
	if ($avail <= 0) { $! = EINTR; return undef }

	$len = $avail if $len > $avail;
	$_[1] = substr($s->{buf}, $self->{pos} - $s->{base}, $len);
	$self->{pos} += $len;
	return $len;
}

sub close {
	my $self = shift;
	my $s    = $self->{station};
	my $id   = $self->{client}->id;
	my $open = $s->{streams}{$id} || [];
	@$open = grep { $_ != $self } @$open;
	return unless ($s->{listeners}{$id} || 0) == $self;
	return $s->{listeners}{$id} = $open->[-1] if @$open;
	delete $s->{streams}{$id};
	$s->release($id);
}

sub opened        { 0 }
sub contentType   { 'mp3' }
sub bitrate       { $_[0]->{station}{bps} * 8 }

1;

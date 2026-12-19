package Plugins::AutoRadioSync::ProtocolHandler;

# Serves a station to one player from the shared ring buffer.
# shortcut: only arsync:// URLs (arsync://host/path = http://host/path); transparent relaying of every radio URL comes after the spike

use strict;

use Errno qw(EINTR);
use Symbol ();

# core treats the stream handler like a socket (Select reads ${*$fh}{...}), so the object is a glob;
# its hash slot holds our fields and stays readable as $self->{...}
use overload '%{}' => sub { \%{ *{ $_[0] } } }, fallback => 1;

use Plugins::AutoRadioSync::Align;
use Plugins::AutoRadioSync::Station;

sub remoteUrl { my $u = $_[-1]; $u =~ s{^arsync://}{http://}; $u }

# load balancers redirect each player to another server: the station is the URL before the redirect;
# a plugin's own URL (sverigesradio://live/132) is the station, whatever it resolves to for this player
sub stationUrl {
	my ($song, $url) = @_;
	my $track = $song && $song->currentTrack;
	my $own = $track && $track->url;
	return $own if $own && $own !~ m{^(?:https?|arsync)://}i;
	return ($track && $track->can('redir') && $track->redir) || remoteUrl($url);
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

	# replace an earlier stream of the same player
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
		# the first byte a player gets must start a frame (MP3 or ADTS): it is elapsed time 0
		my $i = Plugins::AutoRadioSync::Align::frameStart(\$s->{buf}, $self->{pos} - $s->{base});
		if (!defined $i) {
			# 64 KB without two frames in a row: not MP3/ADTS after all
			Plugins::AutoRadioSync::Plugin::fail($s, 'no MP3/AAC frames') if $s->{total} - $self->{pos} > 65536;
			$! = EINTR;
			return undef;
		}
		my $start = $s->{base} + $i;
		my $sec   = $s->timeAt($start);
		if (!defined $sec) { $! = EINTR; return undef }    # not indexed yet
		$self->{pos} = $self->{start} = $start;
		$self->{startSec} = $sec;
		main::DEBUGLOG && Slim::Utils::Log::logger('plugin.autoradiosync')->debug(sprintf("%s first frame at %d (%.3f s)", $self->{client}->name, $start, $sec));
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
	my $s = $self->{station};
	$s->release($self->{client}->id) if ($s->{listeners}{ $self->{client}->id } || 0) == $self;
}

sub opened        { 0 }
sub contentType   { 'mp3' }
sub bitrate       { $_[0]->{station}{bps} * 8 }
sub isRemote      { 1 }
sub isAudioURL    { 1 }
sub canSeek       { 0 }
sub canDirectStream { 0 }
sub getFormatForURL { 'mp3' }

sub getMetadataFor {
	my ($class, $client, $url) = @_;
	my $s = Plugins::AutoRadioSync::Station->find(remoteUrl($url));
	return {
		title  => ($s && ($s->{nowPlaying} || $s->{title})) || remoteUrl($url),
		artist => $s && $s->{nowPlaying} ? $s->{title} : undef,
	};
}

1;

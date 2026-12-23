package Plugins::AutoRadioSync::Station;

# One connection per radio station; keeps the last KEEP_SECONDS in a ring buffer.

use strict;

use HTTP::Request;
use Slim::Networking::Async::HTTP;
use Slim::Utils::Log;
use Slim::Utils::Timers;

use Plugins::AutoRadioSync::Icy;

use constant KEEP_SECONDS => 60;
use constant CLOSE_AFTER  => 30;
use constant RETRY_AFTER  => 10;    # a station that ran at least this long is retried by core when it drops
use constant ALONE_AFTER  => 3;     # a player left alone on it plays it as core does from then on (#50); a restart reopens at once

my $log = logger('plugin.autoradiosync');

my %stations;    # url => station
our %ads;        # url => 1: a connection to it has carried an ad, so a new one may start with one

sub all { values %stations }

sub find { $stations{$_[1]} }

# $src: where to fetch it, if not from $url (a plugin's station)
sub get {
	my ($class, $url, $src) = @_;
	my $self = $stations{$url} ||= $class->_open($url, $src // $url);
	Slim::Utils::Timers::killTimers($self, \&_close);
	return $self;
}

sub _open {
	my ($class, $url, $src) = @_;

	# total = bytes received so far, base = absolute index of buf's first byte
	my $self = bless { opened => Time::HiRes::time(), url => $url, buf => '', base => 0, total => 0, bps => 16000, listeners => {}, scan => 0, fb => [], ft => [], t => 0 }, $class;
	my $http = $self->{http} = Slim::Networking::Async::HTTP->new;

	main::INFOLOG && $log->info("open station $url" . ($src ne $url ? " from $src" : ''));

	$http->send_request({
		request  => HTTP::Request->new(GET => $src),
		onStream => sub {
			my ($http, $dataref) = @_;
			# undef: the read would block (Async::HTTP reads right after the headers); returning 0 would end the stream (#39)
			return 1 unless defined $$dataref;
			if (!$self->{icy}) {
				my $h = $http->response->headers;
				# a file, not a live stream: core plays it, from the start (relays() cannot tell yet, see routing.t)
				if (defined $h->header('Content-Length')) {
					Plugins::AutoRadioSync::Plugin::fail($self, 'not live (Content-Length)');
					return 0;
				}
				$self->{bps}   = int($1) * 125 if ($h->header('icy-br') || '') =~ /(\d+)/;
				$self->{title} = $h->header('icy-name');
				# Async::HTTP always asks for ICY metadata; it must never reach the players
				$self->{icy} = Plugins::AutoRadioSync::Icy->new($h->header('icy-metaint') || 0);
			}
			my $ad = $self->{icy}{ad};
			my ($audio, @titles) = $self->{icy}->strip($$dataref);
			$self->_append($audio);
			$self->{adEnd} = $self->{t} if $ad || $self->{icy}{ad};    # station time: the last ad ends before it
			$ads{$url} = 1 if $self->{icy}{ad};
			main::INFOLOG && $log->info("$url: " . ($ad ? 'the ad is over' : 'an ad starts')) if ($ad || 0) != ($self->{icy}{ad} || 0);
			if (@titles) {
				$self->{nowPlaying} = $titles[-1];
				# core shows it once the player gets there (it delays by the player's buffer);
				# its parsers can die (RadioArtwork on a plugin's URL), which must not cost the others their title
				for (values %{ $self->{listeners} }) {
					eval { Slim::Player::Protocols::HTTP->parseMetadata($_->{client}, undef, "StreamTitle='$titles[-1]';"); 1 }
						or $log->warn("title for " . $_->{client}->name . ": $@");
				}
			}
			return 1;
		},
		onError => sub { $self->_dropped($_[1]) },
		onBody  => sub { $self->_dropped('ended') },
	});

	return $self;
}

# core retries a dropped station like any radio stream, unless it failed at once (then it plays directly)
sub _dropped {
	my ($self, $why) = @_;
	my $retrying = grep { my $song = $_->{client}->streamingSong; $song && $song->retryData } values %{ $self->{listeners} };
	Plugins::AutoRadioSync::Plugin::fail($self, $why, $retrying || Time::HiRes::time() - $self->{opened} > RETRY_AFTER);
}

sub _append {
	my ($self, $data) = @_;
	$self->{buf} .= $data;
	$self->{total} += length $data;
	$self->_index;

	my $excess = int(length($self->{buf}) - KEEP_SECONDS * $self->_bps);    # whole bytes: base indexes the frame index
	if ($excess > 0) {
		substr($self->{buf}, 0, $excess, '');
		$self->{base} += $excess;
		while (@{ $self->{fb} } && $self->{fb}[0] < $self->{base}) { shift @{ $self->{fb} }; shift @{ $self->{ft} } }
	}
}

# station time of every frame start: frames have a fixed playing time, so this is exact
# whatever bitrate the station announces
sub _index {
	my $self = shift;
	my $buf  = \$self->{buf};
	$self->{scan} = $self->{base} if $self->{scan} < $self->{base};
	while (1) {
		my $i = $self->{scan} - $self->{base};
		last if $i + 7 > length $$buf;
		my $len = Plugins::AutoRadioSync::Align::frameLength($buf, $i);
		if (!$len || (@{ $self->{fb} } ? 0 : !Plugins::AutoRadioSync::Align::frameLength($buf, $i + $len))) {
			# not (yet) in step with the frames: find the next frame that is followed by another
			my $j = Plugins::AutoRadioSync::Align::frameStart($buf, $i + ($len ? 0 : 1));
			last unless defined $j && $j != $i;
			$self->{scan} = $self->{base} + $j;
			next;
		}
		push @{ $self->{fb} }, $self->{scan};
		push @{ $self->{ft} }, $self->{t};
		$self->{t} += Plugins::AutoRadioSync::Align::frameDuration($buf, $i);
		$self->{scan} += $len;
	}
}

# index of the first frame starting at or after byte $byte (or one past the end)
sub _frameAt {
	my ($self, $byte) = @_;
	my ($lo, $hi) = (0, scalar @{ $self->{fb} });
	while ($lo < $hi) { my $m = int(($lo + $hi) / 2); $self->{fb}[$m] < $byte ? ($lo = $m + 1) : ($hi = $m) }
	return $lo;
}

# station time of the frame starting at $byte, or undef if not indexed
sub timeAt { my ($self, $byte) = @_; my $k = $self->_frameAt($byte); $k < @{ $self->{fb} } && $self->{fb}[$k] == $byte ? $self->{ft}[$k] : undef }

# first frame start at station time $sec or later (the last frame if beyond), or undef without frames
sub byteAt {
	my ($self, $sec) = @_;
	my $ft = $self->{ft};
	return unless @$ft;
	my ($lo, $hi) = (0, $#$ft);
	while ($lo < $hi) { my $m = int(($lo + $hi) / 2); $ft->[$m] < $sec ? ($lo = $m + 1) : ($hi = $m) }
	return $self->{fb}[$lo];
}

# bytes per second measured over the buffer (the announced bitrate can be wrong or missing);
# the announced one (or 128 kbit/s) until the frame index spans a second
sub _bps {
	my $self = shift;
	my ($fb, $ft) = @$self{qw(fb ft)};
	return $self->{bps} unless @$ft > 1 && $ft->[-1] - $ft->[0] > 1;
	return ($fb->[-1] - $fb->[0]) / ($ft->[-1] - $ft->[0]);
}

sub kbps { int($_[0]->_bps * 8 / 1000 + 0.5) }

# station time at the live edge
sub liveTime { $_[0]->{t} }

# an ad is arriving, or it is not known yet whether one is
sub ad { my $icy = $_[0]->{icy}; !$icy || ($icy->{ad} // 1) }

sub release {
	my ($self, $clientId) = @_;
	delete $self->{listeners}{$clientId};
	Slim::Utils::Timers::setTimer($self, Time::HiRes::time() + CLOSE_AFTER, \&_close) unless %{ $self->{listeners} };
	Slim::Utils::Timers::setTimer($self, Time::HiRes::time() + ALONE_AFTER, \&_alone) if keys %{ $self->{listeners} } == 1;
}

# the one player left restarts and gets the station as core gives it (HTTP::whyNot); not a paused one: the restart would play it;
# nor on a station that sends ads: its new connection could start with one
sub _alone {
	my $self = shift;
	my @l = grep { $_ } values %{ $self->{listeners} };
	return if $self->{closed} || $ads{ $self->{url} } || @l != 1 || !$l[0]->{client}->isPlaying;
	main::INFOLOG && $log->info($l[0]->{client}->name . " is alone on $self->{url}: playing it as core does");
	Plugins::AutoRadioSync::Plugin::restart($l[0]->{client});
}

sub close { $_[0]->_close }

sub _close {
	my $self = shift;
	return if $self->{closed};    # Plugin::fail closed it; its last listener's release set the timer again
	main::INFOLOG && $log->info("close station $self->{url}");
	$self->{closed} = 1;
	Slim::Utils::Timers::killTimers($self, \&_close);
	Slim::Utils::Timers::killTimers($self, \&_alone);
	$self->{http}->disconnect if $self->{http};
	delete $self->{http};
	delete $self->{ref};    # a listener, which holds the station: the cycle would keep its buffer forever
	delete $stations{ $self->{url} } if ($stations{ $self->{url} } || 0) == $self;
}

1;

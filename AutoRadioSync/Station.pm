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
use constant RETRY_AFTER  => 10;    # a station that ran at least this long is reconnected when it drops

my $log = logger('plugin.autoradiosync');

my %stations;    # url => station

sub all { values %stations }

sub find { $stations{$_[1]} }

sub get {
	my ($class, $url) = @_;
	my $self = $stations{$url} ||= $class->_open($url);
	Slim::Utils::Timers::killTimers($self, \&_close);
	return $self;
}

sub _open {
	my ($class, $url) = @_;

	# total = bytes received so far, base = absolute index of buf's first byte
	my $self = bless { opened => Time::HiRes::time(), url => $url, buf => '', base => 0, total => 0, bps => 16000, listeners => {} }, $class;
	my $http = $self->{http} = Slim::Networking::Async::HTTP->new;

	main::INFOLOG && $log->info("open station $url");

	$http->send_request({
		request  => HTTP::Request->new(GET => $url),
		onStream => sub {
			my ($http, $dataref) = @_;
			return 0 unless defined $$dataref;
			if (!$self->{icy}) {
				my $h = $http->response->headers;
				$self->{bps}   = int($1) * 125 if ($h->header('icy-br') || '') =~ /(\d+)/;
				$self->{title} = $h->header('icy-name');
				# Async::HTTP always asks for ICY metadata; it must never reach the players
				$self->{icy} = Plugins::AutoRadioSync::Icy->new($h->header('icy-metaint') || 0);
			}
			my ($audio, @titles) = $self->{icy}->strip($$dataref);
			if (@titles) {
				$self->{nowPlaying} = $titles[-1];
				# core shows it once the player gets there (it delays by the player's buffer)
				Slim::Player::Protocols::HTTP->parseMetadata($_->{client}, undef, "StreamTitle='$titles[-1]';") for values %{ $self->{listeners} };
			}
			$self->_append($audio);
			return 1;
		},
		onError => sub { Plugins::AutoRadioSync::Plugin::fail($self, $_[1]) },
		# a dropped connection: listeners restart, which opens the station again
		onBody  => sub { Plugins::AutoRadioSync::Plugin::fail($self, 'ended', Time::HiRes::time() - $self->{opened} > RETRY_AFTER) },
	});

	return $self;
}

sub _append {
	my ($self, $data) = @_;
	$self->{buf} .= $data;
	$self->{total} += length $data;

	my $excess = length($self->{buf}) - KEEP_SECONDS * $self->{bps};
	if ($excess > 0) {
		substr($self->{buf}, 0, $excess, '');
		$self->{base} += $excess;
	}
}

sub release {
	my ($self, $clientId) = @_;
	delete $self->{listeners}{$clientId};
	Slim::Utils::Timers::setTimer($self, Time::HiRes::time() + CLOSE_AFTER, \&_close) unless %{ $self->{listeners} };
}

sub close { $_[0]->_close }

sub _close {
	my $self = shift;
	main::INFOLOG && $log->info("close station $self->{url}");
	$self->{closed} = 1;
	Slim::Utils::Timers::killTimers($self, \&_close);
	$self->{http}->disconnect if $self->{http};
	delete $self->{http};
	delete $stations{ $self->{url} } if ($stations{ $self->{url} } || 0) == $self;
}

1;

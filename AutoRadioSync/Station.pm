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
	my $self = bless { url => $url, buf => '', base => 0, total => 0, bps => 16000, listeners => {} }, $class;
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
			$self->{nowPlaying} = $titles[-1] if @titles;
			$self->_append($audio);
			return 1;
		},
		onError => sub { $log->error("station $url: $_[1]"); $self->_close },
		onBody  => sub { $log->warn("station $url ended"); $self->_close },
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

sub _close {
	my $self = shift;
	main::INFOLOG && $log->info("close station $self->{url}");
	Slim::Utils::Timers::killTimers($self, \&_close);
	$self->{http}->disconnect if $self->{http};
	delete $self->{http};
	delete $stations{ $self->{url} } if ($stations{ $self->{url} } || 0) == $self;
}

1;

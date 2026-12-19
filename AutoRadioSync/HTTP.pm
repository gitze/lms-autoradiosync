package Plugins::AutoRadioSync::HTTP;

# Takes over http/https from core, hands live MP3 radio on plain Squeezebox
# players to the relay and leaves everything else to core, unchanged.

use strict;
use base qw(Slim::Player::Protocols::HTTP);

use Slim::Player::ProtocolHandlers;

# players that take strm p/a/u like a Squeezebox; bridges report model squeezelite too, only their model name tells
my %native = map { $_ => 1 } qw(squeezebox2 squeezebox3 transporter receiver boom baby fab4 squeezelite squeezeplay);

sub relays {
	my ($client, $song) = @_;
	return 0 unless $client && $song && $native{ $client->model || '' };
	return 0 if ($client->modelName || '') =~ /bridge/i;    # shortcut: bridges stay with core until #3
	return 0 if $client->isSynced(1);    # user-made sync groups sync themselves
	return 0 if $song->duration;         # not live
	return 0 unless ($song->currentTrack->content_type || '') eq 'mp3';    # shortcut: MP3 framing only, AAC later
	return 0 unless ($song->streamUrl || '') =~ m{^https?://}i;
	return !Plugins::AutoRadioSync::Plugin::failed(Plugins::AutoRadioSync::ProtocolHandler::stationUrl($song, $song->streamUrl));
}

sub canDirectStreamSong {
	my $class = shift;
	return 0 if relays(@_);
	return $class->SUPER::canDirectStreamSong(@_);
}

# the relay stream for Song::open's arguments, or undef to let core open it
sub relayed {
	my $args = shift;
	return unless (($args->{transcoder} || {})->{command} || '') eq '-' && relays($args->{client}, $args->{song});
	return Plugins::AutoRadioSync::ProtocolHandler->new($args);
}

sub new { my ($class, $args) = @_; relayed($args) || $class->SUPER::new($args) }

# core re-evaluates only for its own class (a scan may have upgraded http to https)
sub currentTrackHandler { Slim::Player::ProtocolHandlers->handlerForURL($_[2]->url) }

package Plugins::AutoRadioSync::HTTPS;

use strict;
use base qw(Slim::Player::Protocols::HTTPS);

# same as above; written out because SUPER:: binds to the package a sub is compiled in
sub canDirectStreamSong { my $class = shift; Plugins::AutoRadioSync::HTTP::relays(@_) ? 0 : $class->SUPER::canDirectStreamSong(@_) }
sub new                 { my ($class, $args) = @_; Plugins::AutoRadioSync::HTTP::relayed($args) || $class->SUPER::new($args) }
*currentTrackHandler = \&Plugins::AutoRadioSync::HTTP::currentTrackHandler;

1;

package Plugins::AutoRadioSync::HTTP;

# Takes over http/https from core, hands live MP3/AAC radio on plain Squeezebox
# players to the relay and leaves everything else to core, unchanged.

use strict;
use base qw(Slim::Player::Protocols::HTTP);

use Slim::Player::ProtocolHandlers;
use Slim::Utils::Prefs;

my $prefs = preferences('plugin.autoradiosync');

# players that take strm p/a/u like a Squeezebox; bridges report model squeezelite too, only their model name tells
my %native = map { $_ => 1 } qw(squeezebox2 squeezebox3 transporter receiver boom baby fab4 squeezelite squeezeplay);

# players the relay can serve at all (not group players of the Groups plugin, not UPnP/Cast bridges)
sub supported {
	my $client = shift;
	return 0 unless $client && $native{ $client->model || '' };
	# UPnP/Cast bridges ignore strm p/a and report play points to the second at best; AirPlay's takes them (docs/adr/0001)
	return 0 if ($client->modelName || '') =~ /bridge/i && ($client->modelName || '') !~ /^RaopBridge$/i;
	return 1;
}

sub relays {
	my ($client, $song) = @_;
	return 0 unless $song && supported($client);
	return 0 if $prefs->client($client)->get('exclude');    # opted out on its player settings page
	return 0 if $client->isSynced(1);    # user-made sync groups sync themselves
	return 0 if $song->duration;         # not live
	return 0 unless ($song->currentTrack->content_type || '') =~ /^(?:mp3|aac)$/;    # the frame formats Align knows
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

1;

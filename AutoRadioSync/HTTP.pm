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

# why the relay does not take this stream, or undef if it does
sub whyNot {
	my ($client, $song) = @_;
	return 'no song' unless $song;
	return 'player not supported (' . ($client && ($client->modelName || $client->model) || '?') . ')' unless supported($client);
	return 'player excluded' if $prefs->client($client)->get('exclude');    # opted out on its player settings page
	return 'player in a sync group' if $client->isSynced(1);    # user-made sync groups sync themselves
	return 'not live (duration ' . $song->duration . ')' if $song->duration;
	# the frame formats Align knows, asked as Song::open asks: a plugin may say otherwise, and a playlist's
	# next stream is not scanned, so only core's contentType knows it from the URL (#39)
	my $h = $song->currentTrackHandler;
	my $format = ($h && $h->can('formatOverride') ? $h->formatOverride($song) : Slim::Music::Info::contentType($song->currentTrack)) || '';
	return "format '$format'" unless $format =~ /^(?:mp3|aac)$/;
	return 'not http(s)' unless ($song->streamUrl || '') =~ m{^https?://}i;
	return 'a playlist' if Slim::Music::Info::isPlaylist($song->streamUrl);    # e.g. HLS, which a plugin hands to PlayHLS
	my $station = Plugins::AutoRadioSync::ProtocolHandler::stationUrl($song, $song->streamUrl);
	return "$station failed in the relay recently" if Plugins::AutoRadioSync::Plugin::failed($station);
	return;
}

sub relays {
	my ($client, $song) = @_;
	my $why = whyNot($client, $song);
	my $log = Slim::Utils::Log::logger('plugin.autoradiosync');
	my $what = ($client ? $client->name : '?') . ': ' . ($song ? $song->streamUrl : '?');
	if ($why) { main::INFOLOG && $log->info("$what not relayed: $why") }
	else      { main::DEBUGLOG && $log->is_debug && $log->debug("$what relayed") }
	return !$why;
}

sub canDirectStreamSong {
	my $class = shift;
	return 0 if relays(@_);
	return $class->SUPER::canDirectStreamSong(@_);
}

# the relay stream for Song::open's arguments, or undef to let core open it;
# a transcoding player gets it too: core pipes it into that player's own transcoder (stream mode I)
sub relayed {
	my $args = shift;
	return unless relays($args->{client}, $args->{song});
	return Plugins::AutoRadioSync::ProtocolHandler->new($args);
}

sub new { my ($class, $args) = @_; relayed($args) || $class->SUPER::new($args) }

# core re-evaluates only for its own class (a scan may have upgraded http to https)
sub currentTrackHandler { Slim::Player::ProtocolHandlers->handlerForURL($_[2]->url) }

# A plugin with its own scheme on core's HTTP(S) handler (e.g. sverigesradio://) gets the same in front of it:
# a subclass of its handler, or undef. Only if the plugin leaves the connection to core, since the relay replaces it.
sub wrap {
	my $h = shift;
	my $core = 'Slim::Player::Protocols::' . (eval { $h->isa('Slim::Player::Protocols::HTTPS') } ? 'HTTPS' : 'HTTP');
	return if ref $h || !eval { $h->isa($core) } || $h =~ /^(?:Slim::Player::Protocols|Plugins::AutoRadioSync)::|::AutoRadioSync$/;
	return if grep { ($h->can($_) || 0) != ($core->can($_) || 0) } qw(sysread _sysread readMetaData parseMetadata parseHeaders requestString close);

	my $w = "${h}::AutoRadioSync";    # in the plugin's namespace: others name the plugin by it (Material's track source)
	(my $file = "$w.pm") =~ s{::}{/}g;
	$INC{$file} = __FILE__;    # core loads handlers with `use` (tryModuleLoad): this one exists already
	no strict 'refs';
	@{"${w}::ISA"} = ($h);
	*{"${w}::canDirectStreamSong"} = sub { shift; relays(@_) ? 0 : $h->canDirectStreamSong(@_) };
	*{"${w}::new"} = sub { relayed($_[1]) || $h->new($_[1]) };
	return $w;
}

1;

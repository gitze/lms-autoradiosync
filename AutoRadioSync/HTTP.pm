package Plugins::AutoRadioSync::HTTP;

# Takes over http/https from core, hands live MP3/AAC radio on plain Squeezebox
# players to the relay and leaves everything else to core, unchanged.

use strict;
use base qw(Slim::Player::Protocols::HTTP);

use Slim::Player::ProtocolHandlers;
use Slim::Utils::Prefs;

my $prefs = preferences('plugin.autoradiosync');

use constant ALONE => 'alone on the station';    # played as core plays it: direct or through core's proxy (#50)

my %solo;    # station => { client id => client }: players alone on it, as core plays them
my %dropped;    # station => { client id => client }: players on the relay when it dropped, until their retry opens (#56)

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
	my $format = streamFormat($song);
	return "format '$format'" unless $format =~ /^(?:mp3|aac)$/;    # the frame formats Align knows
	return 'not http(s)' unless ($song->streamUrl || '') =~ m{^https?://}i;
	return 'a playlist' if Slim::Music::Info::isPlaylist($song->streamUrl);    # e.g. HLS, which a plugin hands to PlayHLS
	my $station = Plugins::AutoRadioSync::ProtocolHandler::stationUrl($song, $song->streamUrl);
	return "$station failed in the relay recently" if Plugins::AutoRadioSync::Plugin::failed($station);
	return ALONE unless listened($song, $client);
	return;
}

# the song's format, asked as Song::open asks: a plugin may say otherwise, and a playlist's
# next stream is not scanned, so only core's contentType knows it from the URL (#39)
sub streamFormat {
	my $song = shift;
	my $h = $song->currentTrackHandler;
	return ($h && $h->can('formatOverride') ? $h->formatOverride($song) : Slim::Music::Info::contentType($song->currentTrack)) || '';
}

sub relays {
	my ($client, $song) = @_;
	my $why = whyNot($client, $song);
	my $log = Slim::Utils::Log::logger('plugin.autoradiosync');
	delete(($dropped{ station($song) } || {})->{ $client->id }) if $client && $song;
	if    ($client && ($why || '') eq ALONE) { $solo{ station($song) }{ $client->id } = $client }
	elsif ($client && $song) { delete(($solo{ station($song) } || {})->{ $client->id }) }    # on the relay now, or in a sync group (#65)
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

# core hands it the metadata a player reports from its direct stream: does the station send ads?
sub parseMetadata {
	my ($class, $client, $song, $metadata) = @_;
	$Plugins::AutoRadioSync::Station::ads{ station($song) } = 1 if ref $song && $metadata =~ /adw_ad='true'/;
	return $class->SUPER::parseMetadata($client, $song, $metadata);
}

# the players that had the station to themselves join the others on the relay (Plugin::_tick), once these are past the ad
# the relay's connection may have started with; a paused one when it plays again (Plugin::_onResume)
sub gather {
	my $station = shift;
	my @alone = grep { $_->isPlaying } solos($station->{url}) or return;
	return if Plugins::AutoRadioSync::Plugin::inAd($station);
	for my $c (@alone) {
		delete $solo{ $station->{url} }{ $c->id };
		main::INFOLOG && Slim::Utils::Log::logger('plugin.autoradiosync')->info($c->name . ' joins the others on the relay');
		Plugins::AutoRadioSync::Plugin::restart($c);
	}
}

sub new { my ($class, $args) = @_; relayed($args) || $class->SUPER::new($args) }

# Song::getNextSong asks it once core has chosen a playlist's entry, before Song::open (core's HTTP has none)
sub getNextTrack {
	my ($class, $song, $ok) = @_;
	eval { share($song) };    # the choice is not worth the radio
	$ok->();
}

# TuneIn lists one station in several formats (aacp_96, mp3_128), and core plays the next entry on each play
# after a stop (StreamingController::_StopGetNext, clonePlaylistSong): take the one others get from the relay (#48)
sub share {
	my $song   = shift;
	my $client = $song->master;
	return if ($song->isPlaylist || 0) != 1 || (whyNot($client, $song) // '') ne ALONE;    # alone: maybe not on another entry
	my $playlist = Slim::Schema->objectForUrl({ url => $song->_track->url, playlist => 1 }) or return;
	my @core = ($song->_currentTrack, $song->_currentTrackHandler, $song->streamUrl);
	for my $track ($playlist->tracks) {
		next if $track == $core[0];
		_entry($song, $track, Slim::Player::ProtocolHandlers->handlerForURL($track->url), $track->url);
		next if whyNot($client, $song);
		main::INFOLOG && Slim::Utils::Log::logger('plugin.autoradiosync')->info($client->name . ': plays ' . $track->url . ' of the playlist, as others do');
		return;
	}
	_entry($song, @core);
}

# the song's station as the relay keys it: Song::open hands the handler the track's URL. Its streamUrl can be what a
# direct stream of it was redirected to (a load balancer's host, a token), kept for the next open (resume, restart)
sub station { Plugins::AutoRadioSync::ProtocolHandler::stationUrl($_[0], $_[0]->currentTrack->url) }

# other players play the song's station: from the relay, or alone as core plays it. A stream of $client
# itself still open on the relay counts: one opened beside it stays there (C-3PO's probe, #27, #28);
# core closes a player's stream before it opens the next (StreamingController::_Stream)
sub listened {
	my ($song, $client) = @_;
	my $s = Plugins::AutoRadioSync::Station->find(station($song));
	return 1 if $s && !$s->{closed} && grep { $_ } values %{ $s->{listeners} };
	return 1 if _on(\%dropped, station($song), $client);    # the station dropped: the first retry is not alone, the others join it
	return scalar solos(station($song), $client);
}

# core retries the players of a station that dropped: they are still on it, though its streams ended
sub dropped { my $station = shift; $dropped{$station}{ $_->id } = $_ for @_ }

# stations that players play alone, as core does: station => [players]
sub alone { map { my @c = solos($_); @c ? ($_ => \@c) : () } keys %solo }

# the players other than $client (if any) alone on $station; one that stopped or plays something else is not any more
sub solos { _on(\%solo, @_) }

sub _on {
	my ($players, $station, $client) = @_;
	my $on = $players->{$station} or return;
	for my $c (values %$on) {
		my $song = $c->streamingSong;
		delete $on->{ $c->id } if $c->isStopped || !$song || station($song) ne $station;
	}
	delete $players->{$station} unless %$on;
	return grep { !$client || $_->id ne $client->id } values %$on;
}

# $client plays $station as core does, as it did when it was alone there
sub solo { my ($station, $client) = @_; solos($station, $client); exists(($solo{$station} || {})->{ $client->id }) }

# as Song::_getNextPlaylistTrack sets an entry
sub _entry { my $song = shift; $song->_currentTrack($_[0]); $song->_currentTrackHandler($_[1]); $song->streamUrl($_[2]) }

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

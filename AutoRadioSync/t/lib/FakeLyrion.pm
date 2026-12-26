package FakeLyrion;

# Stand-ins for the Lyrion boundaries the plugin talks to: HTTP to the radio
# station, timers, logging, prefs and the player's play point. The plugin's
# own modules run for real on top of them.

use strict;
use warnings;
use Time::HiRes;
use HTTP::Headers;

# the tests' own clock: on a busy machine the run time between two reports would count as offset. It moves 1 us a call,
# so that of two listeners one is the older
my $clock;
BEGIN { $clock = Time::HiRes::time(); no warnings 'redefine'; *Time::HiRes::time = sub () { $clock += 1e-6 } }

BEGIN {
	$INC{$_} = 1 for qw(
		Slim/Plugin/Base.pm Slim/Player/ProtocolHandlers.pm Slim/Player/Source.pm Slim/Player/Squeezebox2.pm
		Slim/Utils/Log.pm Slim/Utils/Prefs.pm Slim/Utils/Timers.pm Slim/Networking/Async/HTTP.pm
		Slim/Player/Protocols/HTTP.pm Slim/Player/Protocols/HTTPS.pm Slim/Control/Request.pm Slim/Music/Info.pm Slim/Schema.pm
		Slim/Networking/Slimproto.pm
	);
}

no warnings 'once';
*main::INFOLOG  = sub () { $FakeLyrion::infolog };    # a test turns it on to read @FakeLyrion::info
*main::DEBUGLOG = sub () { 0 };
*main::WEBUI    = sub () { 0 };

our (@http, %prefs, @titles, $infolog, @info, %playlists, $others);

package Slim::Plugin::Base;          sub initPlugin {}
package Slim::Player::ProtocolHandlers;
my %handlers;
sub registerHandler    { $handlers{ $_[1] } = $_[2] }
sub handlerForProtocol { $handlers{ $_[1] } }
sub handlerForURL      { $_[1] =~ /^(\w+):/ && $handlers{$1} }
sub registeredHandlers { keys %handlers }
sub loadHandler        { my $c = $handlers{ $_[1] }; eval "use $c ()" if $c && $c =~ /::/; $c }    # as core: tryModuleLoad
package Slim::Player::Squeezebox2;   sub playPoint { $_[0]->{pp} }
package Slim::Player::Source;        sub playingSongIndex { 0 }
package Slim::Music::Info;           sub isPlaylist { $_[0] =~ /\.m3u8?\b/ }    # PlayHLS registers m3u8 as a playlist type
# as core's Schema::contentType: the track's type, else (none known yet) the type from the URL's suffix
sub contentType { my $t = shift; $t->content_type // ($t->url =~ /\.(mp3|aac|ogg)$/ ? $1 : 'unk') }

# core's own HTTP handler: what the player gets when the plugin stays out of the way
package Slim::Player::Protocols::HTTP;
sub canDirectStreamSong { 'direct' }
sub new                 { 'core stream' }
# as core: re-evaluates only for its own class (a scan may have upgraded http to https)
sub currentTrackHandler { my ($class, $self, $track) = @_; $class ne __PACKAGE__ ? $class : Slim::Player::ProtocolHandlers->handlerForURL($track->url) }
sub parseMetadata       { push @FakeLyrion::titles, [ $_[1]->id, $_[3] ] }
package Slim::Player::Protocols::HTTPS;
our @ISA = ('Slim::Player::Protocols::HTTP');

package FakeLyrion::Song;
sub new          { my ($c, %a) = @_; bless { duration => 0, type => 'mp3', %a }, $c }
sub streamUrl    { $_[0]{url} = $_[1] if @_ > 1; $_[0]{url} }
sub url          { $_[0]{track} // $_[0]{url} }    # the track's own URL; a plugin's scheme resolves to streamUrl
sub duration     { $_[0]{duration} }
sub currentTrack { $_[0]{entry} // $_[0] }    # the playlist entry it plays; else the song is its own track
sub _track       { $_[0] }
sub track        { $_[0] }    # the entry the user chose
sub title        { $_[0]{title} }
sub _currentTrack        { $_[0]{entry} = $_[1] if @_ > 1; $_[0]{entry} }
sub _currentTrackHandler { $_[0]{handler} = $_[1] if @_ > 1; $_[0]{handler} }
sub master       { $_[0]{client} }
sub content_type { $_[0]{type} }
sub redir        { $_[0]{redir} }
sub isLive       { $_[0]{isLive} = $_[1] if @_ > 1; $_[0]{isLive} }
sub isPlaylist   { $_[0]{playlist} }    # an entry that holds several streams (TuneIn's Tune.ashx)
sub retryData    { $_[0]{retryData} }    # set while core retries a dropped stream
sub currentTrackHandler { $_[0]{handler} // 'Slim::Player::Protocols::HTTP' }

# a remote playlist (Tune.ashx) and its entries, by URL: $FakeLyrion::playlists{$url} = [tracks]
package Slim::Schema;                sub objectForUrl { my $t = $FakeLyrion::playlists{ $_[1]{url} }; $t && bless { t => $t }, 'FakeLyrion::Playlist' }
package FakeLyrion::Playlist;        sub tracks { @{ $_[0]{t} } }

package Slim::Utils::Log;
sub addLogCategory { bless {}, __PACKAGE__ }
sub logger         { bless {}, __PACKAGE__ }
sub info           { push @FakeLyrion::info, $_[1] }
sub AUTOLOAD       { }    # warn, error, debug, is_debug ...
sub import {
	no strict 'refs';
	*{ caller() . '::logger' } = \&logger;
}

package Slim::Utils::Prefs;
sub import { no strict 'refs'; *{ caller() . '::preferences' } = sub { bless {}, __PACKAGE__ } }
sub client { my ($self, $c) = @_; bless { c => $c }, 'FakeLyrion::ClientPrefs' }
sub get    { $FakeLyrion::prefs{server}{$_[1]} // { bufferSecs => 3 }->{$_[1]} }
package FakeLyrion::ClientPrefs;
sub set { my ($self, $k, $v) = @_; $FakeLyrion::prefs{ $self->{c}->id }{$k} = $v }
sub get { my ($self, $k) = @_; $FakeLyrion::prefs{ $self->{c}->id }{$k} // { maintainSync => 1, minSyncAdjust => 10, playDelay => 0, startDelay => 0 }->{$k} }

# notifications: subscribers by filter, and a request as notify passes it
package Slim::Web::Settings;
sub new     { }
sub handler { $_[2] }    # the params the page would be rendered with
package Slim::Player::Client;
our @clients;
sub clients { @clients }
package Slim::Control::Request;
our %subscribers;
sub subscribe   { my ($cb, $filter) = @_; $subscribers{"$cb"} = [$cb, $filter] }
sub unsubscribe { delete $subscribers{"$_[0]"} }
package FakeLyrion::Request;
sub client   { $_[0]{client} }
sub getParam { $_[0]{ $_[1] } }

package Slim::Utils::Timers;
our %timers;
sub setTimer   { my ($obj, $when, $cb, @args) = @_; $timers{"$cb"} = [$obj, $when, $cb, @args] }
sub killTimers { my ($obj, $cb) = @_; delete $timers{"$cb"} }
# time passes: run the timers set on $obj
sub FakeLyrion::fire { my $obj = shift; for (grep { ($_->[0] || 0) == $obj } values %timers) { delete $timers{"$_->[2]"}; $_->[2]->($obj, @$_[3 .. $#$_]) } }

# a player's status messages (STAT): core's handler gets what the plugin passes on
package Slim::Networking::Slimproto;
our %message_handlers = (STAT => sub { push @{ $_[0]{stat} }, substr(${ $_[1] }, 0, 4) });
sub addHandler { $message_handlers{ $_[0] } = $_[1] }
sub FakeLyrion::stat { my ($client, $code) = @_; my $data = $code . "\0" x 49; $message_handlers{STAT}->($client, \$data) }

# a player's StreamingController: what the plugin reads and sets on it
package FakeLyrion::Controller;
sub playerBufferReady { push @{ $_[1]{calls} }, ['bufferReady'] }
sub activePlayers     { @{ $_[0]{active} || [] } }    # the switched-on players of its sync group

package Slim::Networking::Async::HTTP;
sub new          { my $s = bless {}, shift; push @FakeLyrion::http, $s; $s }
sub send_request { $_[0]->{args} = $_[1] }
sub disconnect   { $_[0]->{closed} = 1 }
sub response     { $_[0]->{response} }

package FakeLyrion::Response;
sub headers { $_[0]->{headers} }

package FakeLyrion::Client;
sub new      { my ($c, $id) = @_; bless { id => $id, calls => [] }, $c }
sub id       { $_[0]{id} }
sub name     { $_[0]{id} }
sub requestStatus   { }
sub model           { $_[0]{model} // 'squeezelite' }
sub modelName       { $_[0]{modelName} // 'SqueezeLite' }
sub isSynced        { $_[0]{synced} }
sub outputBufferFullness { $_[0]{obf} // 44100 * 8 * 10 }    # bytes of decoded audio waiting: squeezelite's full output buffer, 10 s
sub pauseForInterval { push @{ $_[0]{calls} }, ['pause', $_[1]] }
sub skipAhead        { push @{ $_[0]{calls} }, ['skip', $_[1]] }
sub execute          { push @{ $_[0]{calls} }, $_[1] }
sub isPlaying        { my ($c, $really) = @_; $c->{paused} || $c->{stopped} ? 0 : $really ? !$c->{waiting} : 1 }    # really: not still waiting to play
sub bufferFullness   { $_[0]{bf} // 0 }    # bytes of the stream in the player's buffer
sub isStopped        { $_[0]{stopped} }
sub isPaused         { $_[0]{paused} }
sub power            { $_[0]{power} // 1 }
sub streamingSong    { $_[0]{streamingSong} }
sub controller       { $_[0]{controller} ||= bless {}, 'FakeLyrion::Controller' }
sub startAt          { push @{ $_[0]{calls} }, ['startAt', $_[1]] }
sub bufferReady      { $_[0]{bufferReady} = $_[1] }

package FakeLyrion;

# MP3 frame, 128 kbit/s, 44.1 kHz, no padding: 417 bytes; $n tags it in byte 4 (the CRC, which nobody checks).
# main_data_begin 0, so every frame decodes on its own (real stations: see t/relay.t, bit reservoir)
sub frame { my $n = shift // 0; pack('C4', 0xFF, 0xFA, 0x90, 0x64) . chr($n % 256) x 2 . "\0" x 2 . chr($n % 256) x 409 }

# deliver a notification such as ['playlist', 'pause', 0] (as core's dispatch names it) to matching subscribers
sub notify {
	my ($client, $cmd, $sub, $value) = @_;
	my $req = bless { client => $client, _newvalue => $value }, 'FakeLyrion::Request';
	for (values %Slim::Control::Request::subscribers) {
		my ($cb, $f) = @$_;
		$cb->($req) if grep({ $_ eq $cmd } @{ $f->[0] }) && grep({ $_ eq $sub } @{ $f->[1] || [$sub] });
	}
}

my @held;    # the streams core holds

# the relay takes a player only where another one plays the station (#50): if none does, one already plays it
# as core does (and is restarted to join), so the relay takes $client
sub busy {
	my ($song, $client) = @_;
	return if Plugins::AutoRadioSync::HTTP::listened($song, $client);
	my $other = FakeLyrion::Client->new('core-' . ++$FakeLyrion::others);
	$other->{streamingSong} = $song;
	return $other if Plugins::AutoRadioSync::HTTP->canDirectStreamSong($other, $song);
	# relayed: it joins players core retries after a drop-out (#56), and opens the station as Song::open does
	push @held, Plugins::AutoRadioSync::HTTP->new({ url => $song->currentTrack->url, client => $other, song => $song, transcoder => { command => '-' } });
	return $other;
}

# a player opens a live station the way Song::open does: through the plugin's handler for its scheme
sub tune {
	my ($url, $client) = @_;
	my $song = FakeLyrion::Song->new(url => $url);
	busy($song, $client);
	return Plugins::AutoRadioSync::HTTP->new({ url => $url, client => $client, song => $song });
}

# the station's HTTP connection opened by the plugin (latest)
sub station_http { $http[-1] }

# send response headers once, then audio chunks, through the plugin's onStream callback
sub feed {
	my ($http, $data, %headers) = @_;
	$http->{response} ||= bless { headers => HTTP::Headers->new(%headers) }, 'FakeLyrion::Response';
	$http->{args}{onStream}->($http, \$data);
}

# read everything a stream has right now
sub drain {
	my $stream = shift;
	my ($out, $buf) = ('');
	while (defined(my $n = $stream->sysread($buf, 4096))) { last unless $n; $out .= $buf }
	return $out;
}

1;

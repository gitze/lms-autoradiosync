package Plugins::AutoRadioSync::Plugin;

# Players tuned to the same live radio stream are synced automatically.
# A player leaves the auto group (alone) as soon as it changes playlist,
# pauses, stops or powers off - the others keep playing.

use strict;
use base qw(Slim::Plugin::Base);

use Slim::Control::Request;
use Slim::Player::Client;
use Slim::Utils::Log;

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.autoradiosync',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_AUTORADIOSYNC',
});

# player id => 1 for players in a group this plugin created
my %auto;

# commands that would otherwise act on the whole sync group: [ dispatch signature, flags ] (copied from Slim::Control::Request)
my @WRAP = (
	[ ['pause', '_newvalue', '_fadein', '_suppressShowBriefly'], [1, 0, 0] ],
	[ ['stop'],                                                  [1, 0, 0] ],
	[ ['mode', 'pause'],                                         [1, 0, 0] ],
	[ ['mode', 'stop'],                                          [1, 0, 0] ],
	[ ['power', '_newvalue', '_noplay'],                         [1, 0, 1] ],
	[ ['playlistcontrol'],                                       [1, 0, 1] ],
	[ ['playlist', 'play',         '_item', '_title', '_fadein'],                [1, 0, 0] ],
	[ ['playlist', 'load',         '_item'],                                     [1, 0, 1] ],
	[ ['playlist', 'resume',       '_item'],                                     [1, 0, 1] ],
	[ ['playlist', 'add',          '_item', '_title'],                           [1, 0, 0] ],
	[ ['playlist', 'append',       '_item', '_title'],                           [1, 0, 0] ],
	[ ['playlist', 'insert',       '_item', '_title'],                           [1, 0, 0] ],
	[ ['playlist', 'clear'],                                                     [1, 0, 0] ],
	[ ['playlist', 'jump',         '_index', '_fadein', '_noplay', '_seekdata'], [1, 0, 0] ],
	[ ['playlist', 'index',        '_index', '_fadein', '_noplay', '_seekdata'], [1, 0, 0] ],
	[ ['playlist', 'playtracks',   '_what', '_listref', '_fadein', '_index'],    [1, 0, 0] ],
	[ ['playlist', 'loadtracks',   '_what', '_listref', '_fadein', '_index'],    [1, 0, 0] ],
	[ ['playlist', 'addtracks',    '_what', '_listref'],                         [1, 0, 0] ],
	[ ['playlist', 'inserttracks', '_what', '_listref'],                         [1, 0, 0] ],
);

my %orig;

sub initPlugin {
	my $class = shift;
	$class->SUPER::initPlugin(@_);

	for my $w (@WRAP) {
		my ($sig, $flags) = @$w;
		my $key = join ' ', grep { !/^[_?]/ } @$sig;
		$orig{$key} = Slim::Control::Request::addDispatch($sig, [ @$flags, sub { _wrapped($key, @_) } ]);
		$log->error("no original dispatch for '$key'") unless $orig{$key};
	}

	Slim::Control::Request::subscribe(\&_onNewSong, [['playlist'], ['newsong']]);
}

sub shutdownPlugin {
	Slim::Control::Request::unsubscribe(\&_onNewSong);

	# shortcut: after a crash the auto groups survive as normal groups (syncgroupid pref); upgrade by persisting %auto if that bites
	for my $client (Slim::Player::Client::clients()) {
		_leave($client) if _inAutoGroup($client);
	}
}

sub getDisplayName { 'PLUGIN_AUTORADIOSYNC' }

sub _wrapped {
	my ($key, $request) = @_;
	my $client = $request->client;

	if ($client && _inAutoGroup($client) && shouldLeave($key, $request->getParam('_newvalue'), $client->power)) {
		main::INFOLOG && $log->info($client->name . " leaves auto group on '$key'");
		_leave($client);
	}

	return $orig{$key} ? $orig{$key}->($request) : $request->setStatusBadDispatch();
}

# pure decision: does this command take the player out of the auto group?
sub shouldLeave {
	my ($key, $newvalue, $powerOn) = @_;

	return !(defined $newvalue && $newvalue eq '0') if $key eq 'pause';                 # unpause keeps the group
	return ((defined $newvalue ? $newvalue eq '0' : $powerOn) ? 1 : 0) if $key eq 'power'; # only power off leaves
	return 1;
}

sub _inAutoGroup {
	my $client = shift;
	return $client->isSynced && !grep { !$auto{$_->id} } $client, $client->syncedWith;
}

sub _leave {
	my $client = shift;
	my @rest = $client->syncedWith;

	delete $auto{$client->id};
	$client->controller->unsync($client);
	delete $auto{$rest[0]->id} if @rest == 1;
}

sub _liveUrl {
	my $client = shift;
	my $song = $client->playingSong or return;
	return unless $song->isRemote && !$song->duration;
	return $song->track->url;
}

sub _onNewSong {
	my $request = shift;
	my $client = $request->client or return;

	return if $client->isSynced;
	delete $auto{$client->id};    # stale flag from a group dissolved elsewhere

	my $url = _liveUrl($client) or return;

	for my $other (Slim::Player::Client::clients()) {
		next if $other == $client || !$other->isPlaying;
		next if $other->isSynced && !_inAutoGroup($other);    # never touch manual groups
		next unless (_liveUrl($other) // '') eq $url;

		main::INFOLOG && $log->info($client->name . " joins " . $other->name . " on $url");
		$other->execute(['sync', $client->id]);    # 'sync' adds the given player to $other's group
		$auto{$_->id} = 1 for $client, $other;
		return;
	}
}

1;

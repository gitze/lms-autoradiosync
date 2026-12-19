package Plugins::AutoRadioSync::PlayerSettings;

# Player settings page: take this player out of the relay.

use strict;
use base qw(Slim::Web::Settings);

use Slim::Utils::Prefs;

my $prefs = preferences('plugin.autoradiosync');

sub name { 'PLUGIN_AUTORADIOSYNC' }

sub needsClient { 1 }

sub page { 'plugins/AutoRadioSync/player.html' }

sub prefs {
	my ($class, $client) = @_;
	return ($prefs->client($client), 'exclude');
}

1;

package Plugins::AutoRadioSync::PlayerSettings;

# Player settings page: take this player out of the relay.

use strict;
use base qw(Slim::Web::Settings);

use Slim::Utils::Prefs;
use Plugins::AutoRadioSync::HTTP;

my $prefs = preferences('plugin.autoradiosync');

sub name { 'PLUGIN_AUTORADIOSYNC' }

sub needsClient { 1 }

# only offered on players the relay can serve (not group players or bridges)
sub validFor { Plugins::AutoRadioSync::HTTP::supported($_[1]) }

sub page { 'plugins/AutoRadioSync/player.html' }

sub prefs {
	my ($class, $client) = @_;
	return ($prefs->client($client), 'exclude');
}

1;

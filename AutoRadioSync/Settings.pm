package Plugins::AutoRadioSync::Settings;

# Admin page: the hidden station groups with their URL and listening players,
# and every player with a checkbox to take it out of the relay (default: in).

use strict;
use base qw(Slim::Web::Settings);

use Plugins::AutoRadioSync::Station;
use Plugins::AutoRadioSync::HTTP;
use Slim::Utils::Prefs;

my $prefs = preferences('plugin.autoradiosync');

sub name { 'PLUGIN_AUTORADIOSYNC' }

sub page { 'plugins/AutoRadioSync/settings.html' }

sub handler {
	my ($class, $client, $params) = @_;

	my @players = sort { $a->name cmp $b->name } grep { Plugins::AutoRadioSync::HTTP::supported($_) } Slim::Player::Client::clients();
	if ($params->{saveSettings}) {
		# an unticked checkbox is not sent at all, so absence means excluded
		$prefs->client($_)->set('exclude', $params->{ 'sync_' . $_->id } ? 0 : 1) for @players;
	}
	$params->{players} = [ map { { id => $_->id, name => $_->name, sync => $prefs->client($_)->get('exclude') ? 0 : 1 } } @players ];

	# players alone on a station play it as core does (#50), shown as direct stream
	my %alone = Plugins::AutoRadioSync::HTTP::alone();
	my %relayed = map { $_->{url} => $_ } Plugins::AutoRadioSync::Station->all;
	$params->{stations} = [
		sort { $a->{url} cmp $b->{url} }
		map {
			my $s = $relayed{$_} || {};
			{
				url     => $_,
				title   => $s->{title} // stationName(@{ $alone{$_} || [] }),
				kbps    => $s->{url} && $s->kbps,
				players => [
					sort { $a->{name} cmp $b->{name} }
					(map { { name => $_->name, direct => 1 } } @{ $alone{$_} || [] }),
					map {
						{
							name        => $_->{client}->name,
							state       => state($_->{client}),
							ref         => ($s->{ref} && $s->{ref} == $_) ? 1 : 0,
							offset      => defined $_->{offset} ? sprintf('%.0f', $_->{offset} * 1000) + 0 : undef,
							corrections => $_->{corrections} || 0,
						}
					} values %{ $s->{listeners} || {} }
				],
			}
		} keys %{ { %relayed, %alone } }
	];

	return $class->SUPER::handler($client, $params);
}

# Lyrion pauses a player it switches off and closes its radio stream only once its buffer is full: no position till then
sub state { my $c = shift; !$c->power ? 'off' : !$c->isPlaying ? 'paused' : undef }

# the station's name as Lyrion shows it for a player's stream (its status: remote_title): the entry the user chose
sub stationName { my $song = $_[0] && $_[0]->streamingSong; my $track = $song && $song->track; $track && $track->title }

1;

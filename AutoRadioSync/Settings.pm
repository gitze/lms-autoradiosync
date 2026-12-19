package Plugins::AutoRadioSync::Settings;

# Read-only admin page: the hidden station groups, their URL and listening players.

use strict;
use base qw(Slim::Web::Settings);

use Plugins::AutoRadioSync::Station;

sub name { 'PLUGIN_AUTORADIOSYNC' }

sub page { 'plugins/AutoRadioSync/settings.html' }

sub handler {
	my ($class, $client, $params) = @_;

	$params->{stations} = [
		sort { $a->{url} cmp $b->{url} }
		map {
			my $s = $_;
			{
				url     => $s->{url},
				title   => $s->{title},
				kbps    => $s->{bps} * 8 / 1000,
				players => [ sort map { $_->{client}->name } values %{ $s->{listeners} } ],
			}
		} Plugins::AutoRadioSync::Station->all
	];

	return $class->SUPER::handler($client, $params);
}

1;

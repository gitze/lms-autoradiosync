#!/usr/bin/perl
# Admin page: every player listed with a checkbox; unticked players are left to core.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/lib";
use FakeLyrion;

my $root = "$FindBin::Bin/..";
unshift @INC, sub { my $f = $_[1]; return unless $f =~ m{^Plugins/AutoRadioSync/(.+)}; open my $fh, '<', "$root/$1" or return; $fh };
require Plugins::AutoRadioSync::Plugin;    # loads the relay, as in Lyrion
require Plugins::AutoRadioSync::Settings;
require Plugins::AutoRadioSync::PlayerSettings;

my $S = 'Plugins::AutoRadioSync::Settings';
my ($kitchen, $office) = map { FakeLyrion::Client->new($_) } qw(kitchen office);
my $group  = FakeLyrion::Client->new('wohnraum');  @$group{qw(model modelName)}  = ('group', 'Group');
my $airplay = FakeLyrion::Client->new('denon');   $airplay->{modelName} = 'RaopBridge';
my $cast   = FakeLyrion::Client->new('xander');    $cast->{modelName}   = 'CastBridge';
@Slim::Player::Client::clients = ($office, $group, $kitchen, $airplay, $cast);

is $S->name, 'PLUGIN_AUTORADIOSYNC', 'the page keeps its name (Lyrion lists it by name; a helper of that name broke the plugin start)';

subtest 'every player is listed, in sync by default' => sub {
	my $p = $S->handler(undef, {});
	is_deeply [ map { [ $_->{id}, $_->{name}, $_->{sync} ] } @{ $p->{players} } ],
		[ [ 'denon', 'denon', 1 ], [ 'kitchen', 'kitchen', 1 ], [ 'office', 'office', 1 ] ], 'sorted by name, all ticked';
};

subtest 'saving: an unticked player is excluded, a ticked one takes part again' => sub {
	$FakeLyrion::prefs{kitchen}{exclude} = 1;
	my $p = $S->handler(undef, { saveSettings => 1, 'sync_kitchen' => 1, 'sync_denon' => 1 });    # office unticked
	ok !$FakeLyrion::prefs{kitchen}{exclude}, 'kitchen takes part again';
	ok $FakeLyrion::prefs{office}{exclude}, 'office excluded';
	is_deeply [ map { $_->{sync} } @{ $p->{players} } ], [ 1, 1, 0 ], 'page shows the saved state';
};

subtest 'just viewing the page changes nothing' => sub {
	$S->handler(undef, {});
	ok $FakeLyrion::prefs{office}{exclude}, 'office still excluded';
};

subtest 'group players and UPnP/Cast bridges are not offered: the relay never plays on them' => sub {
	my $p = $S->handler(undef, {});
	is_deeply [ map { $_->{id} } @{ $p->{players} } ], [qw(denon kitchen office)], 'the AirPlay bridge, kitchen and office';
	$S->handler(undef, { saveSettings => 1, sync_kitchen => 1, sync_office => 1, sync_denon => 1 });
	ok !exists $FakeLyrion::prefs{wohnraum}{exclude}, 'no pref written for the group player';
	ok !exists $FakeLyrion::prefs{xander}{exclude}, 'none for the Cast bridge';
};

# a player alone on a station plays it as core does (#50): the page still shows it there
subtest 'a player alone on a station: listed with its station as direct stream' => sub {
	my $song = $kitchen->{streamingSong} = FakeLyrion::Song->new(url => 'http://radio.test/alone', title => 'SWR3');
	Plugins::AutoRadioSync::HTTP->canDirectStreamSong($kitchen, $song);
	my ($s) = grep { $_->{url} eq 'http://radio.test/alone' } @{ $S->handler(undef, {})->{stations} };
	is_deeply $s->{players}, [ { name => 'kitchen', direct => 1 } ], 'kitchen, direct stream';
	is $s->{title}, 'SWR3', 'the station named as Lyrion names it for the player';
	$kitchen->{stopped} = 1;
	ok !grep({ $_->{url} eq 'http://radio.test/alone' } @{ $S->handler(undef, {})->{stations} }), 'gone once it stops';
};

subtest 'the player settings page shows only for players the relay supports' => sub {
	my $P = 'Plugins::AutoRadioSync::PlayerSettings';
	ok $P->validFor($kitchen), 'squeezelite: shown';
	ok !$P->validFor($group), 'group player: hidden';
	ok $P->validFor($airplay), 'AirPlay bridge: shown';
	ok !$P->validFor($cast), 'Cast bridge: hidden';
};

done_testing;

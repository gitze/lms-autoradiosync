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
require Plugins::AutoRadioSync::Settings;
require Plugins::AutoRadioSync::PlayerSettings;

my $S = 'Plugins::AutoRadioSync::Settings';
my ($kitchen, $office) = map { FakeLyrion::Client->new($_) } qw(kitchen office);
my $group  = FakeLyrion::Client->new('wohnraum');  @$group{qw(model modelName)}  = ('group', 'Group');
my $bridge = FakeLyrion::Client->new('denon');     $bridge->{modelName} = 'RaopBridge';
@Slim::Player::Client::clients = ($office, $group, $kitchen, $bridge);

subtest 'every player is listed, in sync by default' => sub {
	my $p = $S->handler(undef, {});
	is_deeply [ map { [ $_->{id}, $_->{name}, $_->{sync} ] } @{ $p->{players} } ],
		[ [ 'kitchen', 'kitchen', 1 ], [ 'office', 'office', 1 ] ], 'sorted by name, all ticked';
};

subtest 'saving: an unticked player is excluded, a ticked one takes part again' => sub {
	$FakeLyrion::prefs{kitchen}{exclude} = 1;
	my $p = $S->handler(undef, { saveSettings => 1, 'sync_kitchen' => 1 });    # office unticked
	ok !$FakeLyrion::prefs{kitchen}{exclude}, 'kitchen takes part again';
	ok $FakeLyrion::prefs{office}{exclude}, 'office excluded';
	is_deeply [ map { $_->{sync} } @{ $p->{players} } ], [ 1, 0 ], 'page shows the saved state';
};

subtest 'just viewing the page changes nothing' => sub {
	$S->handler(undef, {});
	ok $FakeLyrion::prefs{office}{exclude}, 'office still excluded';
};

subtest 'group players and bridges are not offered: the relay never plays on them' => sub {
	my $p = $S->handler(undef, {});
	is_deeply [ map { $_->{id} } @{ $p->{players} } ], [qw(kitchen office)], 'only kitchen and office';
	$S->handler(undef, { saveSettings => 1, sync_kitchen => 1, sync_office => 1 });
	ok !exists $FakeLyrion::prefs{wohnraum}{exclude}, 'no pref written for the group player';
};

subtest 'the player settings page shows only for players the relay supports' => sub {
	my $P = 'Plugins::AutoRadioSync::PlayerSettings';
	ok $P->validFor($kitchen), 'squeezelite: shown';
	ok !$P->validFor($group), 'group player: hidden';
	ok !$P->validFor($bridge), 'bridge: hidden';
};

done_testing;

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

my $S = 'Plugins::AutoRadioSync::Settings';
my ($kitchen, $office) = map { FakeLyrion::Client->new($_) } qw(kitchen office);
@Slim::Player::Client::clients = ($office, $kitchen);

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

done_testing;

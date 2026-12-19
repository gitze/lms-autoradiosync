#!/usr/bin/perl
# Run: perl AutoRadioSync/t/plugin.t   (fakes the Lyrion classes the plugin touches)
use strict;
use warnings;
use Test::More;

BEGIN { $INC{$_} = 1 for qw(Slim/Plugin/Base.pm Slim/Control/Request.pm Slim/Player/Client.pm Slim/Utils/Log.pm) }
sub main::INFOLOG () { 0 }

my (%dispatch, $subscriber, @clients);

package Slim::Plugin::Base;      sub initPlugin {}
package Slim::Utils::Log;        sub addLogCategory { bless {}, shift } sub error {} sub info {}
package Slim::Player::Client;    sub clients { @clients }
package Slim::Control::Request;
sub addDispatch { my ($sig, $data) = @_; my $k = join ' ', grep { !/^[_?]/ } @$sig; my $old = $dispatch{$k} // sub { push @{$_[0]{ran}}, $k }; $dispatch{$k} = $data->[3]; $old }
sub subscribe   { $subscriber = $_[0] }
sub client      { $_[0]{client} }
sub getParam    { $_[0]{params}{$_[1]} }

package Ctl;   # stands in for Slim::Player::StreamingController
sub new    { bless { players => [] }, shift }
sub unsync { my ($s, $p) = @_; $s->{players} = [ grep { $_ != $p } @{$s->{players}} ]; $p->{ctl} = Ctl->new; push @{$p->{ctl}{players}}, $p; $p->{playing} = 0 }

package Song;
sub isRemote { 1 } sub duration { $_[0]{dur} } sub track { $_[0] } sub url { $_[0]{url} }

package Player;
sub new { my ($c, $id, $url) = @_; my $p = bless { id => $id, playing => 1, power => 1, song => bless({ url => $url, dur => 0 }, 'Song') }, $c; $p->{ctl} = Ctl->new; push @{$p->{ctl}{players}}, $p; $p }
sub id { $_[0]{id} } sub name { $_[0]{id} } sub power { $_[0]{power} } sub isPlaying { $_[0]{playing} }
sub playingSong { $_[0]{song} } sub controller { $_[0]{ctl} }
sub isSynced   { @{$_[0]{ctl}{players}} > 1 }
sub syncedWith { my $s = shift; grep { $_ != $s } @{$s->{ctl}{players}} }
sub execute {  # only 'sync <id>' is used: the given player joins our group
	my ($s, $cmd) = @_; my ($p) = grep { $_->id eq $cmd->[1] } @clients;
	$p->{ctl} = $s->{ctl}; push @{$s->{ctl}{players}}, $p; $p->{song} = $s->{song};
}

package main;

require './AutoRadioSync/Plugin.pm';
my $P = 'Plugins::AutoRadioSync::Plugin';
$P->initPlugin;

# pure decision table
ok  $P->can('shouldLeave')->('pause', undef, 1), 'pause toggle leaves';
ok !$P->can('shouldLeave')->('pause', '0', 1),   'unpause stays';
ok  $P->can('shouldLeave')->('power', '0', 1),   'power off leaves';
ok !$P->can('shouldLeave')->('power', '1', 1),   'power on stays';
ok  $P->can('shouldLeave')->('power', undef, 1), 'power toggle while on leaves';
ok  $P->can('shouldLeave')->('playlist play', undef, 1), 'new station leaves';

my $req = sub { bless { client => $_[0], params => $_[1] || {} }, 'Slim::Control::Request' };

# A plays SRF3, B starts SRF3 -> B joins A
my ($A, $B, $C) = (Player->new('A', 'srf3'), Player->new('B', 'srf3'), Player->new('C', 'other'));
@clients = ($A, $B, $C);
$subscriber->($req->($B));
is_deeply [ sort map { $_->id } @{$A->controller->{players}} ], ['A', 'B'], 'B joined A';

# C plays another station -> untouched
$subscriber->($req->($C));
ok !$C->isSynced, 'other station not synced';

# unpause on B keeps the group, pause takes only B out
my $r = $req->($B, { _newvalue => '0' }); $dispatch{pause}->($r);
ok $B->isSynced, 'unpause keeps group';
$r = $req->($B); $dispatch{pause}->($r);
ok !$B->isSynced && !$A->isSynced, 'pause: B left, group dissolved';
is_deeply $r->{ran}, ['pause'], 'original pause still ran';
ok $A->isPlaying, 'A keeps playing';

# manual group of A+C on srf3: B must not be pulled in, and pause on C must not split it
$C->{song} = $A->{song}; $A->execute(['sync', 'C']);
$B->{playing} = 1;
$subscriber->($req->($B));
ok !$B->isSynced, 'manual group left alone';
$dispatch{pause}->($req->($C));
ok $C->isSynced, 'pause in manual group does not unsync';

# podcasts / files (with duration) are ignored
my ($D, $E) = (Player->new('D', 'pod'), Player->new('E', 'pod'));
$_->{song}{dur} = 300 for $D, $E;
@clients = ($D, $E);
$subscriber->($req->($E));
ok !$E->isSynced, 'non-live content not synced';

done_testing;

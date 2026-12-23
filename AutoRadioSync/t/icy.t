#!/usr/bin/perl
use strict;
use warnings;
use Test::More;
use FindBin;
require "$FindBin::Bin/../Icy.pm";

my $meta = "StreamTitle='A - B';";
$meta .= "\0" x (16 - length($meta) % 16);
my $block  = chr(length($meta) / 16) . $meta;
my $stream = ('a' x 8) . $block . ('b' x 8) . chr(0) . ('c' x 8);

# feed in every possible chunking: audio and titles must come out the same
for my $size (1, 3, 7, 8, 9, 50) {
	my $icy = Plugins::AutoRadioSync::Icy->new(8);
	my ($audio, @titles) = ('');
	for (my $i = 0; $i < length $stream; $i += $size) {
		my ($a, @t) = $icy->strip(substr($stream, $i, $size));
		$audio .= $a;
		push @titles, @t;
	}
	is $audio, 'a' x 8 . 'b' x 8 . 'c' x 8, "audio intact, chunk size $size";
	is_deeply \@titles, ['A - B'], "title found once, chunk size $size";
}

# AdsWizz marks the ad a connection starts with; the blocks after it are empty until it is over
my $pad = sub { my $m = shift; $m .= "\0" x (-length($m) % 16); chr(length($m) / 16) . $m };
my $ads = Plugins::AutoRadioSync::Icy->new(8);
$ads->strip('a' x 8);
is $ads->{ad}, undef, 'before the first block: not known';
$ads->strip($pad->("StreamTitle='';adw_ad='true';insertionType='preroll';"));
ok $ads->{ad}, 'an ad';
$ads->strip('a' x 8 . chr(0));
ok $ads->{ad}, '... goes on through an empty block';
$ads->strip('a' x 8 . $pad->("StreamTitle='';"));
is $ads->{ad}, 0, '... until the next one with metadata';
my $none = Plugins::AutoRadioSync::Icy->new(8);
$none->strip('a' x 8 . chr(0));
is $none->{ad}, 0, 'an empty first block: no ad';
is +Plugins::AutoRadioSync::Icy->new(0)->{ad}, 0, 'no metadata: none known';

my ($plain) = Plugins::AutoRadioSync::Icy->new(0)->strip('xyz');
is $plain, 'xyz', 'no metaint: passthrough';

done_testing;

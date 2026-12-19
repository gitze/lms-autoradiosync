#!/usr/bin/perl
# prove AutoRadioSync/t
use strict;
use warnings;
use Test::More;
use FindBin;
require "$FindBin::Bin/../Align.pm";

my $A = 'Plugins::AutoRadioSync::Align';

# 128 kbit/s, 44.1 kHz MPEG-1 Layer III header without padding: 417-byte frames
my $hdr   = pack 'C4', 0xFF, 0xFB, 0x90, 0x64;
my $frame = $hdr . ("\0" x 413);
my $buf   = "junk\xFF\xFB" . $frame x 3;

is $A->can('frameLength')->(\$frame, 0), 417, 'frame length 128k/44.1k';
is $A->can('frameStart')->(\$buf, 0), 6, 'skips junk and a false sync';
is $A->can('frameStart')->(\$buf, 7), 6 + 417, 'next frame after offset';
is $A->can('frameStart')->(\$buf, 6 + 2 * 417 + 1), undef, 'last frame alone is not trusted';

is $A->can('position')->(16000, 16000, 100, 103.5), 4.5, 'start byte plus time since apparent start';

my $c = $A->can('correction');
is $c->(0.005, 0), undef, 'below 10 ms: nothing';
is $c->(0.015, 0.020), undef, 'below minSyncAdjust: nothing';
is_deeply $c->(0.05, 0), ['pause', 0.05], 'ahead: pause';
is_deeply $c->(-0.05, 0), ['skip', 0.05], 'behind: skip ahead';
is_deeply $c->(-12, 0), ['restart', 12], 'more than 10 s: restart';

# AAC in ADTS: MPEG-4 LC, 48 kHz, stereo, no CRC; $len counts the 7-byte header
sub adts {
	my ($len, $tag) = @_;
	pack('C7', 0xFF, 0xF1, 0x4C, 0x80 | ($len >> 11), ($len >> 3) & 0xFF, (($len & 7) << 5) | 0x1F, 0xFC) . chr($tag // 0) x ($len - 7);
}
my $aac = adts(300);
is $A->can('frameLength')->(\$aac, 0), 300, 'ADTS frame length from its header';
my $abuf = "\xFF\xF1junk" . adts(300, 1) . adts(310, 2) . adts(290, 3);
is $A->can('frameStart')->(\$abuf, 0), 6, 'ADTS: skips junk and a false sync';
is $A->can('frameStart')->(\$abuf, 7), 306, 'ADTS: next frame (frames vary in length)';

done_testing;

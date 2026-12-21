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

is $A->can('position')->(1.0, 100, 103.5), 4.5, 'start time plus time since apparent start';

my $c = $A->can('correction');
is $c->(0.005, 0), undef, 'below 10 ms: nothing';
is $c->(0.015, 0.020), undef, 'below minSyncAdjust: nothing';
is_deeply $c->(0.05, 0), ['pause', 0.05], 'ahead: pause';
is_deeply $c->(-0.05, 0), ['skip', 0.05], 'behind: skip ahead';
is_deeply $c->(-12, 0), ['restart', 12], 'more than 10 s: restart';

# Blanking the frames a decoder would lose (#62). 417-byte frames, 128k 44.1 kHz; main_data_begin $mdb,
# the rest of the side info and the main data 0x55. b1 0xFB: no CRC, 0xFA: CRC; b3 0x64 stereo, 0xC4 mono.
sub mp3 {
	my ($b1, $b3, $mdb) = @_;
	my $crc = $b1 & 1 ? '' : "\xAB\xCD";
	return pack('C4', 0xFF, $b1, 0x90, $b3) . $crc . pack('n', $mdb << 7 | 0x7F) . "\x55" x (417 - 6 - length $crc);
}
is $A->can('crc16')->('123456789'), 0xAEE7, 'CRC-16 of MPEG audio (poly 0x8005, init 0xFFFF)';
{
	my $s = join '', map { mp3(0xFB, 0x64, 460) } 1 .. 3;    # every frame reaches 460 bytes back: the first two are lost
	is $A->can('lostFrames')->(\$s, 0), 2, 'two frames lost';
	my $b = $A->can('blank')->(\$s, 0, 2);
	is length $b, 2 * 417, 'the two frames, same length';
	is substr($b, 4, 32), "\0" x 32, 'first: no main data, main_data_begin 0';
	is substr($b, 417 + 4, 32), pack('n', 381 << 7) . "\0" x 30, 'second: main_data_begin the 381 bytes the first one holds';
	is substr($b, 36, 381) . substr($b, 417 + 36), "\x55" x 762, 'main data bytes kept: the reservoir after them is complete';
	is substr($s, 4, 2), pack('n', 460 << 7 | 0x7F), 'the station buffer is not changed';
	is $A->can('blank')->(\$s, 0, 0), '', 'nothing lost, nothing to blank';

	my $c = mp3(0xFA, 0x64, 460) x 2;
	$b = $A->can('blank')->(\$c, 0, 1);
	is substr($b, 6, 32), "\0" x 32, 'with CRC: side info after it';
	is substr($b, 4, 2), pack('n', $A->can('crc16')->("\x90\x64" . "\0" x 32)), 'CRC over header bytes 3-4 and side info';

	my $m = mp3(0xFB, 0xC4, 460) x 2;
	$b = $A->can('blank')->(\$m, 0, 1);
	is substr($b, 4, 18), "\0" x 17 . "\x55", 'mono: 17 bytes of side info';
}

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

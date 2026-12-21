package Plugins::AutoRadioSync::Align;

# Pure alignment logic, no Lyrion dependencies (tested in t/align.t).

use strict;

use constant MIN_ADJUST => 0.010;    # same limits as Lyrion's checkSync
use constant MAX_ADJUST => 10.0;

# MP3: MPEG-1 Layer III only (what radio stations send)
my @KBPS = (0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320);
my @RATE = (44100, 48000, 32000);

# length of the MP3 or AAC (ADTS) frame whose header starts at $i, or undef
sub frameLength {
	my ($bufref, $i) = @_;
	return if $i + 7 > length $$bufref;
	my ($b0, $b1, $b2, $b3, $b4, $b5) = unpack 'C6', substr($$bufref, $i, 6);
	return unless $b0 == 0xFF;

	if (($b1 & 0xFE) == 0xFA) {    # MP3
		my ($bi, $si, $pad) = ($b2 >> 4, ($b2 >> 2) & 3, ($b2 >> 1) & 1);
		return unless $bi && $bi < 15 && $si < 3;
		return int(144000 * $KBPS[$bi] / $RATE[$si]) + $pad;
	}

	if (($b1 & 0xF6) == 0xF0) {    # ADTS: sync, layer 0
		return unless (($b2 >> 2) & 0xF) < 13;    # sampling frequency index
		my $len = (($b3 & 3) << 11) | ($b4 << 3) | ($b5 >> 5);
		return $len > 7 ? $len : undef;
	}
	return;
}

my @AAC_RATE = (96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350);

# playing time in seconds of the frame at $i (frameLength must have accepted it)
sub frameDuration {
	my ($bufref, $i) = @_;
	my (undef, $b1, $b2) = unpack 'C3', substr($$bufref, $i, 3);
	return 1152 / $RATE[ ($b2 >> 2) & 3 ] if ($b1 & 0xFE) == 0xFA;    # MPEG-1 Layer III
	return 1024 / $AAC_RATE[ ($b2 >> 2) & 0xF ];                        # ADTS (HE-AAC: core rate, same duration)
}

# first offset >= $from where a frame starts and the next frame follows it, or undef
sub frameStart {
	my ($bufref, $from) = @_;
	for (my $i = $from < 0 ? 0 : $from; $i + 7 <= length $$bufref; $i++) {
		my $len = frameLength($bufref, $i) or next;
		return $i if frameLength($bufref, $i + $len);
	}
	return;
}

# frames a decoder loses when a stream starts with the frame at $i (undef: the buffer ends first).
# Stations fill every MP3 frame's bit reservoir (main_data_begin > 0), so the first frame never decodes,
# nor any frame whose main data begins before the first frame's (libmad: layer3.c, the reservoir grows by
# each frame's main data space while frames fail). The relay blanks them (blank, #62). ADTS: none.
sub lostFrames {
	my ($bufref, $i) = @_;
	my ($have, $lost) = (0, 0);
	while (1) {
		return if $i + 8 > length $$bufref;
		my $len = frameLength($bufref, $i) or return $lost;    # no frame here: take it as it is
		my ($b1, $b3) = unpack 'x C x C', substr($$bufref, $i, 4);
		return $lost unless ($b1 & 0xFE) == 0xFA;    # ADTS frames stand alone
		my $crc = $b1 & 1 ? 0 : 2;
		return $lost if (unpack('n', substr($$bufref, $i + 4 + $crc, 2)) >> 7) <= $have;    # main_data_begin
		$have += $len - 4 - $crc - (($b3 >> 6) == 3 ? 17 : 32);    # main data: after header, CRC, side info
		$lost++;
		$i += $len;
	}
}

# copy of the $n frames from $i (those lostFrames counts) that every decoder plays, as silence: no main data,
# main_data_begin at most the reservoir there is (libmad drops a reservoir larger than a frame asks for).
# The bytes stay, so the frames after them find their reservoir. mpg123 plays lost frames padded instead of
# dropping them, 1-2 frames late (#62)
sub blank {
	my ($bufref, $i, $n) = @_;
	my ($out, $have) = ('', 0);
	for (1 .. $n) {
		my $len = frameLength($bufref, $i);
		my $f   = substr($$bufref, $i, $len);
		my ($b1, $b3) = unpack 'x C x C', $f;
		my $crc = $b1 & 1 ? 0 : 2;
		my $si  = ($b3 >> 6) == 3 ? 17 : 32;
		my $mdb = unpack('n', substr($f, 4 + $crc, 2)) >> 7;
		substr($f, 4 + $crc, $si) = pack('n', ($mdb < $have ? $mdb : $have) << 7) . "\0" x ($si - 2);
		substr($f, 4, 2) = pack('n', crc16(substr($f, 2, 2) . substr($f, 6, $si))) if $crc;
		$have += $len - 4 - $crc - $si;
		$out .= $f;
		$i += $len;
	}
	return $out;
}

# CRC-16 of an MPEG audio frame: polynomial 0x8005, start 0xFFFF
sub crc16 {
	my $c = 0xFFFF;
	for my $byte (unpack 'C*', $_[0]) {
		for my $k (reverse 0 .. 7) {
			my $bit = (($byte >> $k) & 1) ^ ($c >> 15);
			$c = ($c << 1) & 0xFFFF;
			$c ^= 0x8005 if $bit;
		}
	}
	return $c;
}

# station position in seconds of a player that started at station time $startSec
sub position {
	my ($startSec, $apparentStart, $now) = @_;
	return $startSec + ($now - $apparentStart);
}

# what to do with a player $delta seconds ahead (+) or behind (-) the reference
sub correction {
	my ($delta, $minAdjust) = @_;
	my $abs = abs $delta;
	return if $abs < MIN_ADJUST || $abs < ($minAdjust || 0);
	return ['restart', $abs] if $abs > MAX_ADJUST;
	return $delta > 0 ? ['pause', $abs] : ['skip', $abs];
}

1;

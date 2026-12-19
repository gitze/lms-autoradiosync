package Plugins::AutoRadioSync::Align;

# Pure alignment logic, no Lyrion dependencies (tested in t/align.t).

use strict;

use constant MIN_ADJUST => 0.010;    # same limits as Lyrion's checkSync
use constant MAX_ADJUST => 10.0;

# MPEG-1 Layer III only. shortcut: MP3 only, upgrade for AAC (ADTS) together with #4
my @KBPS = (0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320);
my @RATE = (44100, 48000, 32000);

# length of the MP3 frame whose header starts at $i, or undef
sub frameLength {
	my ($bufref, $i) = @_;
	return if $i + 4 > length $$bufref;
	my ($b0, $b1, $b2) = unpack 'C3', substr($$bufref, $i, 3);
	return unless $b0 == 0xFF && ($b1 & 0xFE) == 0xFA;
	my ($bi, $si, $pad) = ($b2 >> 4, ($b2 >> 2) & 3, ($b2 >> 1) & 1);
	return unless $bi && $bi < 15 && $si < 3;
	return int(144000 * $KBPS[$bi] / $RATE[$si]) + $pad;
}

# first offset >= $from where a frame starts and the next frame follows it, or undef
sub frameStart {
	my ($bufref, $from) = @_;
	for (my $i = $from < 0 ? 0 : $from; $i + 4 <= length $$bufref; $i++) {
		my $len = frameLength($bufref, $i) or next;
		return $i if frameLength($bufref, $i + $len);
	}
	return;
}

# station position in seconds of a player that started at byte $start
sub position {
	my ($start, $bytesPerSec, $apparentStart, $now) = @_;
	return $start / $bytesPerSec + ($now - $apparentStart);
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

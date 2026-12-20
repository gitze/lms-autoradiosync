package Plugins::AutoRadioSync::HTTPS;

# own file: core loads handler classes by file name

use strict;
use base qw(Slim::Player::Protocols::HTTPS);

use Plugins::AutoRadioSync::HTTP;

# same as in HTTP.pm; written out because SUPER:: binds to the package a sub is compiled in
sub canDirectStreamSong { my $class = shift; Plugins::AutoRadioSync::HTTP::relays(@_) ? 0 : $class->SUPER::canDirectStreamSong(@_) }
sub new                 { my ($class, $args) = @_; Plugins::AutoRadioSync::HTTP::relayed($args) || $class->SUPER::new($args) }
sub getNextTrack        { Plugins::AutoRadioSync::HTTP::getNextTrack(@_) }
# currentTrackHandler stays core's: like core's HTTPS it keeps this class, also for a URL a scan resolved to http

1;

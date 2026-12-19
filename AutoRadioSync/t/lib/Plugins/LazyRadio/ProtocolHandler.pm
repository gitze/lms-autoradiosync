package Plugins::LazyRadio::ProtocolHandler;

# a plugin handler registered by name but not loaded yet (SverigesRadio): core loads it on first use

use strict;
use base qw(Slim::Player::Protocols::HTTPS);

sub new { 'plugin stream' }

1;

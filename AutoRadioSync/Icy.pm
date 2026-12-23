package Plugins::AutoRadioSync::Icy;

# Strips ICY metadata blocks from a radio stream (pure, tested in t/icy.t).
# After every `metaint` audio bytes comes one length byte L, then L*16 bytes of
# metadata such as "StreamTitle='Artist - Title';".

use strict;

sub new {
	my ($class, $metaint) = @_;
	# ad: an ad of the station's ad server is playing (AdsWizz marks it); undef until the first block tells
	return bless { metaint => $metaint, left => $metaint, meta => undef, need => 0, ad => $metaint ? undef : 0 }, $class;
}

# returns (audio bytes, list of StreamTitle values seen in this chunk)
sub strip {
	my ($self, $data) = @_;
	return ($data) unless $self->{metaint};

	my ($audio, @titles) = ('');
	while (length $data) {
		if ($self->{left}) {                      # audio
			my $n = $self->{left} < length $data ? $self->{left} : length $data;
			$audio .= substr($data, 0, $n, '');
			$self->{left} -= $n;
		}
		elsif (!defined $self->{meta}) {          # length byte
			$self->{need} = 16 * ord substr($data, 0, 1, '');
			$self->{meta} = '';
		}
		else {                                    # metadata
			my $n = $self->{need} < length $data ? $self->{need} : length $data;
			$self->{meta} .= substr($data, 0, $n, '');
			$self->{need} -= $n;
		}

		if (defined $self->{meta} && !$self->{need}) {
			push @titles, $1 if $self->{meta} =~ /StreamTitle='(.*?)';/;
			# an empty block: nothing changed
			$self->{ad} = $self->{meta} =~ /adw_ad='true'/ ? 1 : 0 if length $self->{meta} || !defined $self->{ad};
			$self->{meta} = undef;
			$self->{left} = $self->{metaint};
		}
	}
	return ($audio, @titles);
}

1;

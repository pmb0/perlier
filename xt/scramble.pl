#!/usr/bin/env perl
# Same code, same output: formats every corpus file as written and with its
# whitespace scrambled (random, and all on one line where possible); the
# results must be identical. Prints the first differing lines per file.
#   perl xt/scramble.pl [FILE...]
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);
use FindBin;
use lib "$FindBin::RealBin/../lib",
  "$FindBin::RealBin/../blib/arch",
  "$FindBin::RealBin/../t/lib";
use File::Find;
use Perlier;
use Perlier::Test::Scramble qw(scramble);

my $root = "$FindBin::RealBin/..";
my $p = Perlier->new(verify => 0);
my @files = @ARGV;
find(sub { push @files, $File::Find::name if /\.p[ml]\z/ }, "$root/corpus")
  if !@files;

my ($ok, $bad) = (0, 0);
for my $f (sort @files) {
  my $src = do {
    open my $fh, '<:encoding(UTF-8)', $f or die "$f: $!";
    local $/;
    <$fh>;
  };
  my ($want) = $p->format_text($src);
  my @fails;
  for my $variant (['oneline'], ['random', 1], ['random', 2]) {
    my ($got) = $p->format_text(scramble($p, $src, @$variant));
    push @fails, [join(':', @$variant), $want, $got] if $got ne $want;
  }
  (my $rel = $f) =~ s{^\Q$root\E/corpus/}{};
  if (!@fails) {
    $ok++;
    next;
  }
  $bad++;
  my ($variant, $w, $g) = @{$fails[0]};
  my @w = split /\n/, $w;
  my @g = split /\n/, $g;
  my ($i) =
    grep { ($w[$_] // '') ne ($g[$_] // '') } 0 .. ($#w > $#g ? $#w : $#g);
  say "$rel ($variant), line ", $i + 1, ':';
  say '  want: ', $w[$_] // '<eof>' for $i .. $i + 2;
  say '  got:  ', $g[$_] // '<eof>' for $i .. $i + 2;
}
say "stable: $ok, unstable: $bad";
exit($bad ? 1 : 0);

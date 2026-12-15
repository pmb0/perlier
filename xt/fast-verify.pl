#!/usr/bin/env perl
# The fast verification must never pass what B::Deparse would refuse. For
# every Perl file under the given directories (the corpus by default) that
# formatting changes and the fast path accepts, this compiles both versions
# and compares their op trees. Run on large code bases, such as perl's own
# library: perl xt/fast-verify.pl $(perl -MConfig -e 'print $Config{privlib}')
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

use FindBin ();
use lib "$FindBin::RealBin/../lib";
use Encode ();
use File::Find ();
use Perlier;

my @dirs = @ARGV ? @ARGV : ("$FindBin::RealBin/../corpus");
my @files;
File::Find::find(
  {
    no_chdir => 1,
    wanted => sub { push @files, $_ if !-l && -f && /\.(?:pm|pl|t)\z/ },
  },
  @dirs,
);

my $p = Perlier->new(check_stable => 0);
my ($fast, $compiled, $unsafe) = (0, 0, 0);
for my $file (sort @files) {
  open my $fh, '<:raw', $file or next;
  my $bytes = do {
    local $/;
    <$fh>;
  };
  my ($text, $encoding) = Perlier::_decode($bytes);
  my ($out) = eval { $p->format_text($text) } or next;
  next if $out eq $text;
  my ($was, $is) = map { $p->parse($_)->root_node } $text, $out;
  if (!Perlier::Verify::_same_tokens($was, $text, $is, $out)) {
    $compiled++;
    next;
  }
  $fast++;
  my $v = Perlier::Verify->new(perlier => $p, file => $file, full => 1);
  my $why = $v->differences(
    $text,
    $out,
    $bytes,
    Encode::encode($encoding, $out),
  );
  # Code that exits while compiled, as skip_all does, has no op tree to
  # compare: no verdict either
  next if !defined $why || $why =~ /cannot verify|op tree not compared/;
  $unsafe++;
  say "UNSAFE $file: $why";
}
say "fast: $fast, compiled: $compiled, fast but refused by B::Deparse: $unsafe";
exit !!$unsafe;

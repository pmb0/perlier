#!/usr/bin/env perl
# Regenerates the examples section of README.md from examples/*.pl: each
# example after perltidy (defaults) and after perlier.
#   perl xt/readme.pl           rewrite README.md
#   perl xt/readme.pl --check   exit 1 if README.md is out of date
use v5.36;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/../blib/arch";
use IPC::Run3 qw(run3);
use Perlier;

my $root = "$FindBin::RealBin/..";
my $readme = "$root/README.md";
my $check = @ARGV && $ARGV[0] eq '--check';

my $perlier = Perlier->new(verify => 0);
my $text = slurp($readme);
my ($start, $end) = ('<!-- comparison:start -->', '<!-- comparison:end -->');
die "README.md lacks the $start/$end markers\n"
  if $text !~ /\Q$start\E.*\Q$end\E/s;

my $section = "$start\n" . comparison() . "$end";
(my $new = $text) =~ s/\Q$start\E.*\Q$end\E/$section/s;

if ($check) {
  say $new eq $text
    ? 'README.md is up to date'
    : 'README.md is out of date: run perl xt/readme.pl';
  exit($new eq $text ? 0 : 1);
}
open my $fh, '>:raw', $readme or die "$readme: $!";
print {$fh} $new;

# Per example: its title, then perltidy (defaults) and perlier side by side
sub comparison () {
  my $out = '';
  for my $file (sort glob "$root/examples/*.pl") {
    my $src = slurp($file);
    my ($title) = $src =~ /^#: (.*)$/m;
    $src =~ s/^#:.*\n//mg;
    my $tidy = run(['perltidy', '-npro', '-st', '-se'], $src);
    my ($formatted) = $perlier->format_text($src);
    $out .=
      "### $title\n\n<table>\n<tr><th>perltidy</th><th>perlier</th></tr>\n<tr>\n" .
      cell($tidy) .
      cell($formatted) .
      "</tr>\n</table>\n\n";
  }
  return $out;
}

sub cell ($code) {
  $code =~ s/\n*\z/\n/;
  return "<td>\n\n```perl\n$code```\n\n</td>\n";
}

sub run ($cmd, $in) {
  run3 $cmd, \$in, \my $out, \my $err;
  die "@$cmd: $err" if $?;
  return $out;
}

sub slurp ($file) {
  open my $fh, '<:raw', $file or die "$file: $!";
  local $/;
  return <$fh>;
}

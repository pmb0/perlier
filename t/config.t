use v5.26;
use warnings;
use feature qw(signatures);
use Test2::V0;
no warnings qw(experimental::signatures); # Test2::V0 turns all warnings on

use File::Path qw(make_path);
use File::Temp qw(tempdir);

use Perlier;
use Perlier::Config;

use Cwd ();

# A new directory tree per subtest; resolved, as perlier reports it
my $root;
sub fresh() {
  $root = Cwd::abs_path(tempdir(CLEANUP => 1));
}
fresh();

sub put($path, $text) {
  my $file = "$root/$path";
  make_path($file =~ s{/[^/]+\z}{}r);
  open my $fh, '>', $file or die "$file: $!";
  print {$fh} $text;
  close $fh;
  return $file;
}

put('.prettierrc', <<~'YAML');
  # shared with the JavaScript of the project
  printWidth: 90
  semi: false
  overrides:
    - files: "*.t"
      options:
        printWidth: 70
    - files: ["script/**", "bin/*"]
      excludeFiles: "bin/keep"
      options:
        printWidth: 100
  YAML
put('lib/.perlierrc.json', '{ "printWidth": 120 }');
put($_, '')
  for qw(x.pl t/a.t lib/A.pm lib/A/B.pm script/sub/run bin/run bin/keep);

is(
  {
    map { $_ => Perlier::Config::for_file("$root/$_") } qw(
      x.pl t/a.t lib/A.pm lib/A/B.pm script/sub/run bin/run bin/keep
    ),
  },
  {
    'x.pl' => { print_width => 90 },
    't/a.t' => { print_width => 70 },
    'lib/A.pm' => { print_width => 120 },
    'lib/A/B.pm' => { print_width => 120 },
    'script/sub/run' => { print_width => 100 },
    'bin/run' => { print_width => 100 },
    'bin/keep' => { print_width => 90 },
  },
  '.perlierrc on top of .prettierrc, each the nearest; overrides by glob',
);

is(
  Perlier::Config::for_file("$root/lib/../t/a.t"),
  { print_width => 70 },
  'the directory a file is really in counts, not the path to it',
);

subtest 'globs as minimatch reads them' => sub {
  fresh();
  put('g/.perlierrc', <<~'YAML');
    overrides:
      - files: "[ab].pm"
        options: { printWidth: 3 }
      - files: "{x,y}/*.t"
        options: { printWidth: 5 }
      - files: "\\[z].pm"
        options: { printWidth: 7 }
    YAML
  put($_, '') for qw(g/a.pm g/c.pm g/x/1.t g/[z].pm);
  is(
    [
      map { Perlier::Config::for_file("$root/g/$_") } qw(
        a.pm c.pm x/1.t [z].pm
      ),
    ],
    [{ print_width => 3 }, {}, { print_width => 5 }, { print_width => 7 }],
  );
  put(
    'u/.perlierrc',
    "overrides:\n  - files: '{a,b'\n    options: { printWidth: 3 }\n",
  );
  put('u/a', '');
  like(
    dies { Perlier::Config::for_file("$root/u/a") },
    qr/unbalanced braces in '\{a,b'/,
  );
};

subtest 'includePaths: directories for verifying, relative to the file' => sub {
  fresh();
  put('p/.perlierrc', "includePaths: [vendor/lib, /opt/x]\n");
  put('p/t/x.t', '');
  put('q/.perlierrc', "includePaths: vendor\n");
  put('q/x.pl', '');
  is(Perlier::Config::for_file("$root/p/t/x.t"), {
    inc => ["$root/p/vendor/lib", '/opt/x'],
  });
  like(
    dies { Perlier::Config::for_file("$root/q/x.pl") },
    qr/includePaths: not a list of directories/,
  );
};

subtest 'a configuration that changes is read again' => sub {
  fresh();
  put('c/.perlierrc', "printWidth: 4\n");
  put('c/x.pl', '');
  my $first = Perlier::Config::for_file("$root/c/x.pl");
  put('c/.perlierrc', "printWidth: 8\n");
  my $second = Perlier::Config::for_file("$root/c/x.pl");
  Perlier::Config::clear_cache();
  is(
    [$first, $second, Perlier::Config::for_file("$root/c/x.pl")],
    [{ print_width => 4 }, { print_width => 8 }, { print_width => 8 }],
    'changed files at once, new ones after clear_cache',
  );
};

subtest 'invalid values name the file and the option' => sub {
  fresh();
  my $file = put('bad/.perlierrc', '{ "printWidth": 0 }');
  like(
    dies { Perlier::Config::for_file("$root/bad/x.pl") },
    qr/^\Q$file\E: printWidth: not a positive integer/,
  );
};

done_testing;

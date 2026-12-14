#!/usr/bin/perl
use strict;
use warnings;
use DynaLoader;

$| = 1;

my $dylib = shift @ARGV or die "Usage: mediabridge.pl <path-to-MediaBridge.dylib> [once|loop]\n";
my $mode  = shift @ARGV || 'loop';

my $lib = DynaLoader::dl_load_file($dylib, 0)
    or die "dl_load_file failed: " . DynaLoader::dl_error() . "\n";

my $fn_name = ($mode eq 'once') ? 'airnotch_media_bridge_once' : 'airnotch_media_bridge_loop';
my $sym = DynaLoader::dl_find_symbol($lib, "_$fn_name")
       || DynaLoader::dl_find_symbol($lib, $fn_name)
       or die "dl_find_symbol($fn_name) failed\n";

DynaLoader::dl_install_xsub("main::run_bridge", $sym);
run_bridge();

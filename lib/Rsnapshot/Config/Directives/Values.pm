package Rsnapshot::Config::Directives::Values;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Value ();
use Rsnapshot::Config::Error ();

# Free-form string directives: rsync/ssh/du arguments and the verbosity levels

our $VERSION = '0.01';

sub _cfg_directive_rsync_short_args {
	my $state = shift(@_);
	my $config = $state->config;
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		# must be in the format '-abcde'
		if (0 == Rsnapshot::Value::is_valid_rsync_short_args($value)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - rsync_short_args \"$value\" not in correct format");
		return $line_syntax_ok;
		}
		else {
			$config->{'rsync_short_args'} = $value;
		$line_syntax_ok = 1;
		return $line_syntax_ok;
		}

	return $line_syntax_ok;
}

sub _cfg_directive_rsync_long_args {
	my $state = shift(@_);
	my $config = $state->config;
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		$config->{'rsync_long_args'} = $value;
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

sub _cfg_directive_ssh_args {
	my $state = shift(@_);
	my $config = $state->config;
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($state->default_ssh_args) && defined($config->{'ssh_args'})) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num,
				"$line - global ssh_args can only be set once, but is already set.  Perhaps you wanted to use a per-backup-point ssh_args instead."
			);
		return $line_syntax_ok;
		}
		else {
			$config->{'ssh_args'} = $value;
		$line_syntax_ok = 1;
		return $line_syntax_ok;
		}

	return $line_syntax_ok;
}

sub _cfg_directive_du_args {
	my $state = shift(@_);
	my $config = $state->config;
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		$config->{'du_args'} = $value;
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

sub _cfg_directive_verbose {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (1 == Rsnapshot::Value::is_valid_loglevel($value)) {
			if (!defined($state->verbose)) {
				$state->set_verbose($value);
			} elsif($state->verbose < $value ) {
				Rsnapshot::Log::print_warn( $state, "The verbosity-level is \"$state->verbose\" despite subsequent declaration at line $file_line_num.");
			}

		$line_syntax_ok = 1;
		return $line_syntax_ok;
		}
		else {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - verbose must be a value between 1 and 5");
		return $line_syntax_ok;
		}

	return $line_syntax_ok;
}

sub _cfg_directive_loglevel {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (1 == Rsnapshot::Value::is_valid_loglevel($value)) {
			if (!defined($state->loglevel)) {
				$state->set_loglevel($value);
			}

		$line_syntax_ok = 1;
		return $line_syntax_ok;
		}
		else {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - loglevel must be a value between 1 and 5");
		return $line_syntax_ok;
		}

	return $line_syntax_ok;
}

1;

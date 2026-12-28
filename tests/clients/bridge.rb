require 'etc'

module Etc
  class << self
    alias_method :__ug_accept_getpwuid, :getpwuid
    def getpwuid(uid = Process.uid)
      pw = __ug_accept_getpwuid(uid)
      return pw unless uid == Process.uid && ENV['UG_ACCEPT_HOME'] && !ENV['UG_ACCEPT_HOME'].empty?
      Struct.new(:name, :dir, :uid).new(pw.name, ENV['UG_ACCEPT_HOME'], pw.uid)
    end
  end
end

$LOAD_PATH.unshift(File.join(ENV.fetch('UG_CORE'), 'lib'))
require 'services'

module UG
  class Guard
    def check_start!(paths: [])
      true
    end
  end

  module Services
    class Runner
      def guard_check!(_entry)
        true
      end

      def confinement_for(_entry, _home)
        nil
      end
    end
  end
end

# frozen_string_literal: true

require "spin_move"

puts "version=#{SpinMove::VERSION}"
puts "init_count=#{SpinMove.init_count}"
puts "ascii=#{SpinMove.label("ruby")}"
puts "trimmed=#{SpinMove.label("  spinel  ")}"
puts "unicode=#{SpinMove.label("ルビー ruby")}"
puts "tags=#{SpinMove.join_tags(["ruby", "", "  ", "ルビー", nil, "native"])}"
puts "empty_tags=#{SpinMove.join_tags([])}"

begin
  SpinMove.label("   ")
  puts "blank_error=missed"
rescue ArgumentError => e
  puts "blank_error=#{e.message}"
end

begin
  SpinMove.label(nil)
  puts "nil_error=missed"
rescue ArgumentError => e
  puts "nil_error=#{e.message}"
end

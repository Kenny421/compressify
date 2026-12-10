# frozen_string_literal: true

require "cgi"

module Compressify
  # Render text into the output image; never mutate the source blob.
  class ImageWatermark
    POSITIONS = %w[bottom_right bottom_left top_right top_left center].freeze

    def self.validate!(options)
      raise ArgumentError, "watermark must be a hash" unless options.is_a?(Hash)

      options = options.symbolize_keys
      text = options[:text]
      raise ArgumentError, "watermark text must contain 1 to 100 characters" unless text.is_a?(String) && text.strip.length.between?(1, 100)
      raise ArgumentError, "watermark text must be a single line" if text.match?(/[\x00-\x1f\x7f]/)
      raise ArgumentError, "invalid watermark position" unless POSITIONS.include?(options.fetch(:position, :bottom_right).to_s)

      begin
        opacity = Float(options.fetch(:opacity, 0.6))
      rescue ArgumentError, TypeError
        raise ArgumentError, "watermark opacity must be between 0 and 1"
      end
      raise ArgumentError, "watermark opacity must be between 0 and 1" unless opacity.finite? && opacity.positive? && opacity <= 1
      options.merge(opacity: opacity)
    end

    def self.call(image, options)
      options = validate!(options)
      # Pango text markup must never interpret user-provided text as markup.
      font_size = [[(image.width * 0.035).round, 12].max, 96].min
      mask = Vips::Image.text(CGI.escapeHTML(options[:text]), font: "sans bold #{font_size}", dpi: 72)
      raise ArgumentError, "watermark text could not be rendered" unless mask.width.positive? && mask.height.positive?

      margin = [([image.width, image.height].min * 0.025).round, 1].max
      available_width = [image.width - 2 * margin, 1].max
      available_height = [image.height - 2 * margin, 1].max
      scale = [available_width.to_f / mask.width, available_height.to_f / mask.height, 1.0].min
      mask = mask.resize(scale) if scale < 1.0
      mask = mask.cast(:uchar)
      x, y = position_for(image, mask, margin, options.fetch(:position, :bottom_right).to_s)

      # A black shadow keeps translucent white text legible on light photographs.
      shadow = mask.new_from_image([0, 0, 0]).bandjoin((mask * (options[:opacity] * 0.7)).cast(:uchar)).copy(interpretation: :srgb)
      mark = mask.new_from_image([255, 255, 255]).bandjoin((mask * options[:opacity]).cast(:uchar)).copy(interpretation: :srgb)
      image = image.colourspace(:srgb)
      offset = [[(font_size / 16.0).round, 1].max, image.width - mask.width, image.height - mask.height].min
      image = image.composite2(shadow, :over, x: [x + offset, image.width - mask.width].min, y: [y + offset, image.height - mask.height].min)
      image.composite2(mark, :over, x: x, y: y)
    end

    def self.position_for(image, mark, margin, position)
      left = [margin, image.width - mark.width].min
      right = [image.width - mark.width - margin, 0].max
      top = [margin, image.height - mark.height].min
      bottom = [image.height - mark.height - margin, 0].max
      case position
      when "bottom_left" then [left, bottom]
      when "top_right" then [right, top]
      when "top_left" then [left, top]
      when "center" then [(image.width - mark.width) / 2, (image.height - mark.height) / 2]
      else [right, bottom]
      end
    end
    private_class_method :position_for
  end
end

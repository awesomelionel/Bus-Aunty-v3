class ImageRenderer
  WIDTH  = 800
  HEIGHT = 480

  # Returns a singleton Ferrum browser instance.
  # Uses a persistent process with multiple tabs (not one process per render).
  def self.browser
    opts = {
      headless: true,
      window_size: [WIDTH, HEIGHT],
      timeout: 15,
      browser_options: { "no-sandbox": nil },
    }
    opts[:browser_path] = ENV["BROWSER_PATH"] if ENV["BROWSER_PATH"].present?
    @browser ||= Ferrum::Browser.new(**opts)
  end

  # Renders the HTML for a device's widgets into a 1-bit grayscale PNG.
  # Returns binary PNG data as a String.
  def render(device, widget_data)
    html = build_html(device, widget_data)
    png  = screenshot(html)
    convert_to_1bit(png)
  end

  private

  def build_html(device, widget_data)
    # Use ActionController::Base renderer to render the widget template
    renderer = ActionController::Base.renderer.new(
      http_host: "localhost",
    )
    renderer.render(
      template:  "widgets/bus_timing",
      layout:    "display",
      assigns:   { device: device, widget_data: widget_data },
    )
  end

  def screenshot(html)
    page = self.class.browser.create_page
    page.content = html
    page.screenshot(full: false, quality: 100)
  ensure
    page&.close
  end

  def convert_to_1bit(png_data)
    image = MiniMagick::Image.read(png_data, "png")
    image.combine_options do |b|
      b.colorspace "Gray"
      b.threshold  "50%"
      b.depth      1
      b.type       "Bilevel"
    end
    image.to_blob
  end
end

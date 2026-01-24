<!--- This file is synced from hanakai-rb/repo-sync -->

[actions]: https://github.com/hanami/hanami-router/actions
[chat]: https://discord.gg/naQApPAsZB
[forum]: https://discourse.hanakai.org
[rubygem]: https://rubygems.org/gems/hanami-router

# Hanami Router [![Gem Version](https://badge.fury.io/rb/hanami-router.svg)][rubygem] [![CI Status](https://github.com/hanami/hanami-router/workflows/CI/badge.svg)][actions]

[![Forum](https://img.shields.io/badge/Forum-dc360f?logo=discourse&logoColor=white)][forum]
[![Chat](https://img.shields.io/badge/Chat-717cf8?logo=discord&logoColor=white)][chat]

## Installation

Add this line to your application's Gemfile:

```ruby
gem "hanami-router"
```

And then execute:

```shell
$ bundle
```

Or install it yourself as:

```shell
$ gem install hanami-router
```

## Getting Started

Create a file named `config.ru`

```ruby
# frozen_string_literal: true
require "hanami/router"

app = Hanami::Router.new do
  get "/", to: ->(env) { [200, {}, ["Welcome to Hanami!"]] }
end

run app
```

From the shell:

```shell
$ bundle exec rackup
```

## Usage

__Hanami::Router__ is designed to work as a standalone framework or within a
context of a [Hanami](http://hanamirb.org) application.

For the standalone usage, it supports neat features:

### A Beautiful DSL:

```ruby
Hanami::Router.new do
  root                to: ->(env) { [200, {}, ["Hello"]] }
  get "/lambda",      to: ->(env) { [200, {}, ["World"]] }
  get "/dashboard",   to: Dashboard::Index
  get "/rack-app",    to: RackApp.new

  permanent_redirect "/legacy", to: "/"

  mount Api::App, at: "/api"

  scope "admin" do
    get "/users", to: Users::Index
  end
end
```

### Fixed string matching:

```ruby
Hanami::Router.new do
  get "/hanami", to: ->(env) { [200, {}, ["Hello from Hanami!"]] }
end
```

### String matching with variables:

```ruby
Hanami::Router.new do
  get "/flowers/:id", to: ->(env) { [200, {}, ["Hello from Flower no. #{ env["router.params"][:id] }!"]] }
end
```

### Variables Constraints:

```ruby
Hanami::Router.new do
  get "/flowers/:id", id: /\d+/, to: ->(env) { [200, {}, [":id must be a number!"]] }
end
```

### String matching with globbing:

```ruby
Hanami::Router.new do
  get "/*match", to: ->(env) { [200, {}, ["This is catch all: #{ env["router.params"].inspect }!"]] }
end
```

### String matching with optional tokens:

```ruby
Hanami::Router.new do
  get "/hanami(.:format)" to: ->(env) { [200, {}, ["You"ve requested #{ env["router.params"][:format] }!"]] }
end
```

### Support for the most common HTTP methods:

```ruby
endpoint = ->(env) { [200, {}, ["Hello from Hanami!"]] }

Hanami::Router.new do
  get     "/hanami", to: endpoint
  post    "/hanami", to: endpoint
  put     "/hanami", to: endpoint
  patch   "/hanami", to: endpoint
  delete  "/hanami", to: endpoint
  trace   "/hanami", to: endpoint
  options "/hanami", to: endpoint
end
```

### Root:

```ruby
Hanami::Router.new do
  root to: ->(env) { [200, {}, ["Hello from Hanami!"]] }
end
```

### Redirect:

```ruby
Hanami::Router.new do
  get "/redirect_destination", to: ->(env) { [200, {}, ["Redirect destination!"]] }
  permanent_redirect "/legacy",     to: "/redirect_destination"
  temporary_redirect "/today",      to: "/redirect_destination"
  permanent_redirect "/learn-more", to: "https://hanamirb.org/"
  permanent_redirect "/chat",       to: URI("xmpp://myapp.net/")

  # For less common codes (303, 307, 308), use redirect with an explicit code:
  redirect "/submit", to: "/result", code: 303
end
```

### Named routes:

```ruby
router = Hanami::Router.new(scheme: "https", host: "hanamirb.org") do
  get "/hanami", to: ->(env) { [200, {}, ["Hello from Hanami!"]] }, as: :hanami
end

router.path(:hanami) # => "/hanami"
router.url(:hanami)  # => "https://hanamirb.org/hanami"
```


### Scopes:

```ruby
router = Hanami::Router.new do
  scope "animals" do
    scope "mammals" do
      get "/cats", to: ->(env) { [200, {}, ["Meow!"]] }, as: :cats
    end
  end
end

# and it generates:

router.path(:animals_mammals_cats) # => "/animals/mammals/cats"
```



### Mount Rack applications:

Mounting a Rack application will forward all kind of HTTP requests to the app,
when the request path matches the `at:` path.

```ruby
Hanami::Router.new do
  mount MyRackApp.new, at: "/foo"
end
```

### Duck typed endpoints:

Everything that responds to `#call` is invoked as it is:

```ruby
Hanami::Router.new do
  get "/hanami",     to: ->(env) { [200, {}, ["Hello from Hanami!"]] }
  get "/rack-app",   to: RackApp.new
  get "/method",     to: ActionControllerSubclass.action(:new)
end
```

### Implicit Not Found (404):

```ruby
router = Hanami::Router.new
router.call(Rack::MockRequest.env_for("/unknown")).status # => 404
```

### Explicit Not Found:

```ruby
router = Hanami::Router.new(not_found: ->(_) { [499, {}, []]})
router.call(Rack::MockRequest.env_for("/unknown")).status # => 499
```

### Params

Inside a block endpoint, `params` returns all the params for the request, with symbol keys. Path params override body params of the same name, and body params override query string params of the same name.

You can also read each source on its own: `path_params`, `query_params` and `body_params`. The query string and body are parsed only when you first ask for them. If they cannot be parsed, the endpoint returns 400 Bad Request.

The hashes these methods return belong to the current request, and you can change them. `path_params` returns the same hash as `env["router.path_params"]`, so changes to it show up there too.

```ruby
Hanami::Router.new do
  patch "/books/:id" do
    # PATCH /books/1?page=2, with the form body title=Dune
    path_params  # => {id: "1"}
    query_params # => {page: "2"}
    body_params  # => {title: "Dune"}
    params       # => {title: "Dune", page: "2", id: "1"}
  end
end
```

`body_params` includes the fields and files from a multipart form, so a file upload works without any body parser:

```ruby
Hanami::Router.new do
  post "/uploads" do
    file = params[:file] # => {filename: "photo.jpg", type: "image/jpeg", tempfile: #<Tempfile>, ...}
    "Uploaded #{file[:filename]}"
  end
end
```

In any other endpoint, use `Hanami::Router::Params` for the same params:

```ruby
Hanami::Router.new do
  patch "/books/:id", to: ->(env) {
    params = Hanami::Router::Params.new(env)

    params.path  # => {id: "1"}
    params.query # => {page: "2"}
    params.body  # => {title: "Dune"}
    params.to_h  # => {title: "Dune", page: "2", id: "1"}

    [200, {}, ["Book #{params[:id]}"]]
  }
end
```

If the query string or body cannot be parsed, `Params` raises `Hanami::Router::ParamsParsingError`. Rescue this in your endpoint to return 400 Bad Request.

The path params alone are also in `env["router.path_params"]`.

`env["router.params"]` holds path params, query string params and form-urlencoded body params together, so it can't tell you where a param came from.

### Body Parsers

Rack ignores request bodies unless they come from a form submission.
This means some configuration is required for requests that either
include multipart form data, or body text of a different content type.

__Hanami::Router__ includes a feature enables body parsing for specific MIME Types.
It comes with a built-in multipart form parser, a JSON parser, and also
the ability to pass custom parsers.

#### Multipart Form Parsing

To enable multipart form parameters in Hanami, include the following
code in your `config.ru` file:

```
require "hanami/middleware/body_parser"
use Hanami::Middleware::BodyParser, :form
```

⚠️ **If you're working with file upload forms, you'll almost certainly want to
enable this parser because things will not work as expected otherwise.** ⚠️


#### JSON Parsing

If we have a JSON endpoint, the payload isn't available in the params hash:

```ruby
Rack::Request.new(env).params # => {}
```

```ruby
# frozen_string_literal: true

require "hanami/router"
require "hanami/middleware/body_parser"

app = Hanami::Router.new do
  patch "/books/:id", to: ->(env) { [200, {}, [env["router.params"].inspect]] }
end

use Hanami::Middleware::BodyParser, :json
run app
```

```shell
curl http://localhost:2300/books/1    \
  -H "Content-Type: application/json" \
  -H "Accept: application/json"       \
  -d '{"published":"true"}'           \
  -X PATCH

# => [200, {}, ["{:published=>\"true\",:id=>\"1\"}"]]
```

If the json can't be parsed an exception is raised:

```ruby
Hanami::Middleware::BodyParser::BodyParsingError
```

##### `multi_json`

If you want to use a different JSON backend, include `multi_json` in your `Gemfile`.

#### Custom Parsers

```ruby
# frozen_string_literal: true

require "hanami/router"
require "hanami/middleware/body_parser"

# See Hanami::Middleware::BodyParser::Parser
class XmlParser < Hanami::Middleware::BodyParser::Parser
  def mime_types
    ["application/xml", "text/xml"]
  end

  # Parse body and return a Hash
  def parse(body)
    # parse xml
  rescue SomeXmlParsingError => e
    raise Hanami::Middleware::BodyParser::BodyParsingError.new(e)
  end
end

app = Hanami::Router.new do
  patch "/authors/:id", to: ->(env) { [200, {}, [env["router.params"].inspect]] }
end

use Hanami::Middleware::BodyParser, XmlParser
run app
```

```shell
curl http://localhost:2300/authors/1 \
  -H "Content-Type: application/xml" \
  -H "Accept: application/xml"       \
  -d '<name>LG</name>'               \
  -X PATCH

# => [200, {}, ["{:name=>\"LG\",:id=>\"1\"}"]]
```

## Testing

```ruby
# frozen_string_literal: true

require "hanami/router"

router = Hanami::Router.new do
  get "/books/:id", to: "books.show", as: :book
end

route = router.recognize("/books/23")
route.verb      # "GET"
route.endpoint  # => "books.show"
route.params    # => {:id=>"23"}
route.routable? # => true

route = router.recognize(:book, id: 23)
route.verb      # "GET"
route.endpoint  # => "books.show"
route.params    # => {:id=>"23"}
route.routable? # => true

route = router.recognize("/books/23", {}, method: :post)
route.verb      # "POST"
route.routable? # => false
```

## Contributing

1. Fork this repo to your account and clone it locally (`git clone git@github.com:your-pseudo/your-cloned-repo.git`)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Install the dependencies (`bundle install`)
4. Run tests, they should all pass (`rake spec`)
5. Make your changes & check that the tests still pass. Add some test cases if needed.
6. Commit your changes (`git commit -am 'Add some feature'`)
7. Push to the branch (`git push origin my-new-feature`)
8. Create new Pull Request on Github with some context on what you're trying to fix or to improve with this contribution

Thank you for contributing!

## Links

- [User documentation](https://hanamirb.org)
- [API documentation](http://rubydoc.info/gems/hanami-router)


## License

See `LICENSE` file.


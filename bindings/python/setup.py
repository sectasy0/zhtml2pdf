from setuptools import setup, find_packages

setup(
  name="zhtml2pdf",
  version="0.0.1",
  description="Python bindings for libzhtml2pdf to convert HTML files to PDF using WebKit2",
  author="sectasy0",
  author_email="sectasy0@gmail.com",
  url="https://pypi.org/project/zhtml2pdf/",
  license="MIT",
  packages=find_packages(where="src"),
  package_dir={"": "src"},
  include_package_data=True,
  python_requires=">=3.6",
  classifiers=[
    "Programming Language :: Python :: 3",
    "License :: OSI Approved :: MIT License",
    "Operating System :: OS Independent",
  ],
)
